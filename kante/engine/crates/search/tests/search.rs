//! Behaviour of the geocoder on a small hand-made world.

use kante_core::region::{AT, CH, DE};
use kante_core::{LatLon, Station, Timetable};
use kante_search::{build_from_raw, Hit, HitKind, PoiInfo, RawData, SearchIndex, CLASS_NATURE, CLASS_PLACE_MAJOR, CLASS_PLACE_MINOR, CLASS_POI};

fn ll(lat: f64, lon: f64) -> LatLon {
    LatLon::from_deg(lat, lon)
}

fn tt_with_stations(feed_version: &str, rows: &[(&str, &str, f64, f64, u32, bool)]) -> Timetable {
    let mut tt = Timetable { feed_version: feed_version.into(), ..Timetable::default() };
    for &(id, name, lat, lon, weight, rail) in rows {
        let gi = tt.push_meta_str(id);
        let nm = tt.push_meta_str(name);
        tt.stations.push(Station { gtfs_id: gi, name: nm, pos: ll(lat, lon), didok: 0, weight, modes: if rail { 1 } else { 4 }, pad: 0 });
    }
    tt.rebuild_station_stops();
    tt
}

const BERN: (f64, f64) = (46.9488, 7.4391);
const ZURICH: (f64, f64) = (47.3782, 8.5402);

fn world() -> SearchIndex {
    let tt = tt_with_stations(
        "test-feed",
        &[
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
        ],
    );
    let mut raw = RawData::default();

    // Bundesgasse in Bern: 1…40 and a 3a, running east.
    for n in 1..=40u32 {
        raw.add_addr("Bundesgasse", &n.to_string(), "3011", "Bern", ll(46.9462, 7.4380 + n as f64 * 0.0002));
    }
    raw.add_addr("Bundesgasse", "3a", "3011", "Bern", ll(46.9463, 7.4386));
    // Mapped twice (building and entrance): must appear once.
    raw.add_addr("Bundesgasse", "7", "3011", "Bern", ll(46.94621, 7.43941));
    // No town, no postcode: inherits them from its neighbours.
    raw.add_addr("Bundesgasse", "42", "", "", ll(46.9462, 7.4466));
    // Postcode only / town only.
    raw.add_addr("Schauplatzgasse", "9", "3011", "", ll(46.9471, 7.4420));
    raw.add_addr("Schauplatzgasse", "11", "", "Bern", ll(46.9471, 7.4422));
    raw.add_addr("Kornhausplatz", "18", "3011", "Bern", ll(46.9488, 7.4471));
    raw.add_addr("Kornhausplatz", "12-14", "3011", "Bern", ll(46.9486, 7.4472));
    // The same street name in three towns.
    raw.add_addr("Bahnhofstrasse", "10", "8001", "Zürich", ll(47.3681, 8.5400));
    raw.add_addr("Bahnhofstrasse", "12", "8001", "Zürich", ll(47.3690, 8.5398));
    raw.add_addr("Bahnhofstrasse", "100", "8001", "Zürich", ll(47.3760, 8.5396));
    raw.add_addr("Bahnhofstrasse", "10", "2502", "Biel/Bienne", ll(47.1340, 7.2440));
    raw.add_addr("Bahnhofstr.", "10", "3600", "Thun", ll(46.7560, 7.6290));
    raw.add_addr("Rue du Mont-Blanc", "3", "1201", "Genève", ll(46.2074, 6.1466));
    raw.add_addr("Rue du 23-Juin", "5", "2900", "Porrentruy", ll(47.4150, 7.0750));
    // A named way without any address: found by name, located by its neighbours.
    raw.add_street("Zytgloggelaube", &[ll(46.9479, 7.4478), ll(46.9479, 7.4486), ll(46.9479, 7.4494)]);
    // The way of a street that also has addresses joins it.
    raw.add_street("Bundesgasse", &[ll(46.9461, 7.4382), ll(46.9461, 7.4460)]);

    raw.add_poi("Bern", "Berne Berna", "City", 70, CLASS_PLACE_MAJOR, "", "", ll(46.9485, 7.4522), 4);
    raw.add_poi_tags("place:city", 30);
    raw.add_poi("Zürich", "Zurich Zurigo", "City", 70, CLASS_PLACE_MAJOR, "", "", ll(47.3744, 8.5410), 8);
    raw.add_poi("Wabern", "", "Village", 52, CLASS_PLACE_MINOR, "", "", ll(46.9290, 7.4480), 12);
    raw.add_poi("Zytglogge", "Zeitglockenturm Clock Tower", "Attraction", 60, CLASS_POI, "3011", "Bern", ll(46.9480, 7.4478), 16);
    raw.add_poi("Coop", "", "Supermarket", 34, CLASS_POI, "3011", "Bern", ll(46.9486, 7.4397), 20);
    raw.add_poi("Coop", "", "Supermarket", 34, CLASS_POI, "8001", "Zürich", ll(47.3767, 8.5422), 24);
    raw.add_poi("Coop", "", "Supermarket", 34, CLASS_POI, "3600", "Thun", ll(46.7570, 7.6280), 28);
    raw.add_poi("Dr. Noyer", "apotheke pharmacie", "Pharmacy", 32, CLASS_POI, "3011", "Bern", ll(46.9481, 7.4376), 32);
    raw.add_poi_tags("amenity:pharmacy shop:chemist", 4);
    raw.add_poi("Universität Bern", "", "University", 62, CLASS_POI, "3012", "Bern", ll(46.9511, 7.4379), 36);
    raw.add_poi("Zentrum Paul Klee", "", "Museum", 62, CLASS_POI, "3006", "Bern", ll(46.9491, 7.4743), 40);
    raw.add_poi("Paul Klee", "", "Café", 30, CLASS_POI, "1025", "Saint-Sulpice", ll(46.5182, 6.5680), 44);
    raw.add_poi("Verkehrshaus der Schweiz", "Swiss Museum of Transport", "Museum", 62, CLASS_POI, "6006", "Luzern", ll(47.0528, 8.3365), 48);
    raw.add_poi("McDonald's", "", "Fast food", 28, CLASS_POI, "3011", "Bern", ll(46.9487, 7.4403), 52);
    // No address tags: the locality comes from the nearest addresses.
    raw.add_poi("Bundeshaus", "", "Government office", 48, CLASS_POI, "", "", ll(46.9465, 7.4442), 56);
    raw.add_poi_tags("office:government", 3);
    raw.add_poi("Gurten", "", "Peak", 36, CLASS_NATURE, "", "", ll(46.9173, 7.4438), 60);
    // Restaurants, found by what they serve as well as by name.
    raw.add_poi("Da Mario", "", "Restaurant", 33, CLASS_POI, "3011", "Bern", ll(46.9490, 7.4410), 64);
    raw.add_poi_info(&PoiInfo { cuisine: "Italian, Pizza".into(), website: "https://damario.example".into(), opening_hours: "Mo-Sa 11:00-23:00".into(), ..PoiInfo::default() }, "italian italienisch pizza pizzeria");
    raw.add_poi_tags("amenity:restaurant", 12);
    raw.add_poi("Napoli", "", "Restaurant", 30, CLASS_POI, "8001", "Zürich", ll(47.3770, 8.5400), 68);
    raw.add_poi_info(&PoiInfo { cuisine: "Pizza".into(), ..PoiInfo::default() }, "pizza pizzeria");
    raw.add_poi_tags("amenity:restaurant", 5);
    raw.add_poi("Sakura", "", "Restaurant", 30, CLASS_POI, "3011", "Bern", ll(46.9478, 7.4430), 72);
    raw.add_poi_info(&PoiInfo { cuisine: "Sushi, Japanese".into(), image: "https://commons.wikimedia.org/wiki/Special:FilePath/Sakura.jpg?width=400".into(), wikidata: "Q4242".into(), ..PoiInfo::default() }, "sushi japanese japanese japanisch");
    raw.add_poi_tags("amenity:restaurant tourism:hotel", 8);
    raw.add_poi("Tibits", "", "Restaurant", 33, CLASS_POI, "3011", "Bern", ll(46.9486, 7.4403), 76);
    raw.add_poi_info(&PoiInfo { diet: "Vegan options, Vegetarian".into(), ..PoiInfo::default() }, "vegan vegetarian vegetarisch");
    raw.add_poi_tags("amenity:restaurant", 6);
    // Found only by kind, never by a name typed: a cash machine without a name, a toilet with one, a car park.
    raw.add_tag_only("", "UBS", "Cash machine", "amenity:atm", "", "", ll(46.9484, 7.4395), 80, &PoiInfo { wheelchair: "yes".into(), ..PoiInfo::default() });
    raw.add_tag_only("WC Bahnhof", "", "Toilets", "amenity:toilets", "Bahnhofplatz", "1", ll(46.9483, 7.4392), 84, &PoiInfo::default());
    raw.add_tag_only("", "", "Car park", "amenity:parking", "", "", ll(46.9500, 7.4380), 88, &PoiInfo::default());
    build_from_raw(&tt, &raw)
}

fn names(hits: &[Hit]) -> Vec<&str> {
    hits.iter().map(|h| h.name.as_str()).collect()
}

fn first(ix: &SearchIndex, q: &str) -> Hit {
    ix.search(q, None, 5).into_iter().next().unwrap_or_else(|| panic!("no result for {q:?}"))
}

#[test]
fn word_order_does_not_matter() {
    let ix = world();
    assert_eq!(first(&ix, "bern bahnhof").name, "Bern, Bahnhof");
    assert_eq!(first(&ix, "bahnhof bern").name, "Bern, Bahnhof");
    assert_eq!(first(&ix, "3 rue du mont-blanc genève").name, "Rue du Mont-Blanc 3");
    assert_eq!(first(&ix, "genève mont-blanc rue du 3").name, "Rue du Mont-Blanc 3");
}

#[test]
fn case_diacritics_and_swiss_spellings() {
    let ix = world();
    for q in ["zürich hb", "ZURICH HB", "zuerich hb", "zurich hbf", "Zürich Hauptbahnhof", "zurigo hb"] {
        assert_eq!(first(&ix, q).name, "Zürich HB", "{q}");
    }
    for q in ["geneve aero", "Genève-Aéroport", "genf flughafen", "geneva airport"] {
        assert_eq!(first(&ix, q).name, "Genève-Aéroport", "{q}");
    }
    for q in ["genf", "geneva", "geneve", "Genève"] {
        assert_eq!(first(&ix, q).name, "Genève", "{q}");
    }
    for q in ["st gallen", "st. gallen", "sankt gallen", "saint gallen", "sankt gal"] {
        assert_eq!(first(&ix, q).name, "St. Gallen", "{q}");
    }
    for q in ["bahnhofstr 10 zurich", "bahnhofstr. 10 zürich", "Bahnhofstrasse 10, 8001 Zürich", "bahnhofstraße 10 zuerich"] {
        let h = first(&ix, q);
        assert_eq!((h.name.as_str(), h.detail.as_str()), ("Bahnhofstrasse 10", "8001 Zürich"), "{q}");
    }
    // "Bahnhofstr." in the data is the same street as "Bahnhofstrasse" in the query.
    assert_eq!(first(&ix, "bahnhofstrasse 10 thun").detail, "3600 Thun");
    assert_eq!(first(&ix, "mcdonalds").name, "McDonald's");
    assert_eq!(first(&ix, "mcdonald's bern").name, "McDonald's");
}

#[test]
fn the_last_word_is_a_prefix_every_word_must_match() {
    let ix = world();
    assert_eq!(first(&ix, "bern bah").name, "Bern, Bahnhof");
    assert_eq!(first(&ix, "zyt").name, "Zytglogge");
    assert_eq!(first(&ix, "geneve aer").name, "Genève-Aéroport");
    // A longer first word also works as a prefix…
    assert_eq!(first(&ix, "uni bern").name, "Universität Bern");
    // …and a word that matches nowhere finds nothing; with others, it is left out (below anything that matched it all).
    assert!(ix.search("xylophon", None, 5).is_empty());
    assert_eq!(first(&ix, "bern xylophon").name, first(&ix, "bern").name);
    assert!(ix.search("", None, 5).is_empty());
    assert!(ix.search("  ,; ", None, 5).is_empty());
    assert!(ix.search("bern", None, 0).is_empty());
    assert_eq!(ix.search("b", None, 3).len(), 3);
}

#[test]
fn stations_rank_by_weight_and_exact_names_first() {
    let ix = world();
    let bern = ix.search("bern", None, 6);
    assert_eq!(bern[0].name, "Bern");
    assert_eq!(bern[0].kind, HitKind::Station);
    assert_eq!(bern[0].id, "st:8507000");
    assert_eq!(bern[0].station, Some(0));
    assert_eq!(bern[0].detail, "");
    assert_eq!(bern[1].name, "Bern, Bahnhof");
    // The city is offered too, after the big stations.
    let city = bern.iter().position(|h| h.kind == HitKind::Poi && h.name == "Bern").expect("city of Bern");
    assert!(city >= 2, "{:?}", names(&bern));
    assert_eq!(bern[city].detail, "City");

    assert_eq!(names(&ix.search("zurich", None, 2)), ["Zürich HB", "Zürich Oerlikon"]);
    assert_eq!(first(&ix, "z").name, "Zürich HB");
    // A canton suffix is not a name: "be" means Bern, not "Busswil BE".
    assert_eq!(names(&ix.search("be", None, 2)), ["Bern", "Bellinzona"]);
    // The stop's own name counts as a full match, busier stop first.
    assert_eq!(names(&ix.search("bundesplatz", None, 2)), ["Luzern, Bundesplatz", "Bern, Bundesplatz"]);
    assert_eq!(first(&ix, "wankdorf").name, "Bern Wankdorf");
    assert_eq!(first(&ix, "jungfraujoch").name, "Jungfraujoch");
    // Stations before places before streets for the same words.
    let k: Vec<HitKind> = ix.search("zytglogge", None, 5).iter().map(|h| h.kind).collect();
    assert_eq!(k, [HitKind::Poi, HitKind::Address]);
}

#[test]
fn rail_stations_answer_to_bahnhof_and_hb() {
    let ix = world();
    assert_eq!(first(&ix, "bern hb").name, "Bern");
    assert_eq!(names(&ix.search("bern bahnhof", None, 2)), ["Bern, Bahnhof", "Bern"]);
    assert_eq!(first(&ix, "gare genève").name, "Genève");
    assert_eq!(first(&ix, "basel hb").name, "Basel SBB");
}

#[test]
fn places_and_categories() {
    let ix = world();
    let z = first(&ix, "zytglogge");
    assert_eq!((z.kind, z.detail.as_str()), (HitKind::Poi, "Attraction · Bern"));
    assert_eq!(z.id, "poi:16");
    assert_eq!(z.station, None);
    // Most of the name typed beats an exact match on something obscure.
    assert_eq!(first(&ix, "paul klee").name, "Zentrum Paul Klee");
    // Name + locality.
    let v = ix.search("luzern verkehrshaus", None, 3);
    assert_eq!(v[0].name, "Verkehrshaus der Schweiz");
    assert_eq!(v[0].detail, "Museum · Luzern");
    assert_eq!(first(&ix, "coop thun").detail, "Supermarket · Thun");
    // Other names of a place, and the category word in another language.
    assert_eq!(first(&ix, "zeitglockenturm").name, "Zytglogge");
    assert_eq!(first(&ix, "apotheke").name, "Dr. Noyer");
    assert_eq!(first(&ix, "pharmacie bern").name, "Dr. Noyer");
    // A place without address tags gets its locality from the houses around it.
    assert_eq!(first(&ix, "bundeshaus").detail, "Government office · Bern");
    assert_eq!(first(&ix, "gurten").detail, "Peak · Bern");
    assert_eq!(first(&ix, "wabern").detail, "Village · 3011 Bern");
}

#[test]
fn house_numbers() {
    let ix = world();
    for q in ["bundesgasse 3 bern", "bundesgasse 3", "Bundesgasse 3, 3011 Bern", "3 bundesgasse", "bern bundesgasse 3", "bundesgasse 3 3011"] {
        let h = first(&ix, q);
        assert_eq!((h.kind, h.name.as_str(), h.detail.as_str()), (HitKind::Address, "Bundesgasse 3", "3011 Bern"), "{q}");
        assert!(h.id.starts_with("addr:"));
    }
    assert_eq!(first(&ix, "bundesgasse 3a").name, "Bundesgasse 3a");
    assert_eq!(first(&ix, "Bundesgasse 3A bern").name, "Bundesgasse 3a");
    // Still typing the number: the exact house, then 3a, then 30…39.
    let typing = ix.search("bundesgasse 3", None, 6);
    assert_eq!(names(&typing)[..2], ["Bundesgasse 3", "Bundesgasse 3a"]);
    assert!(typing[2..].iter().all(|h| h.name.starts_with("Bundesgasse 3") && h.name.len() == "Bundesgasse 30".len()), "{:?}", names(&typing));
    // Not the last word: only the exact house and its letter variants (then at most the street itself).
    let done = ix.search("bundesgasse 3 bern", None, 6);
    assert_eq!(names(&done)[..2], ["Bundesgasse 3", "Bundesgasse 3a"]);
    assert!(done[2..].iter().all(|h| h.name == "Bundesgasse"), "{:?}", names(&done));
    // A range is found by its first number.
    assert_eq!(first(&ix, "kornhausplatz 12").name, "Kornhausplatz 12-14");
    // An address query puts the address first even where a stop has the street's name.
    let k = ix.search("kornhausplatz 18", None, 3);
    assert_eq!((k[0].kind, k[0].name.as_str()), (HitKind::Address, "Kornhausplatz 18"));
    // Street name, number and postcode pick the right town.
    assert_eq!(first(&ix, "bahnhofstrasse 10 8001").detail, "8001 Zürich");
    assert_eq!(first(&ix, "bahnhofstrasse 10 biel").detail, "2502 Biel/Bienne");
    assert_eq!(ix.search("bahnhofstrasse 10", None, 5).iter().filter(|h| h.name == "Bahnhofstrasse 10").count(), 3);
    // A number that belongs to the street name.
    assert_eq!(first(&ix, "rue du 23 juin 5").name, "Rue du 23-Juin 5");
    assert_eq!(first(&ix, "rue du 23 juin").name, "Rue du 23-Juin");
    // The same house mapped twice is one result.
    assert_eq!(ix.search("bundesgasse 7 bern", None, 5).iter().filter(|h| h.name.starts_with("Bundesgasse 7")).count(), 1);
}

#[test]
fn the_street_while_the_number_is_missing() {
    let ix = world();
    let s = ix.search("bundesgas", None, 5).into_iter().find(|h| h.kind == HitKind::Address).expect("street");
    assert_eq!((s.name.as_str(), s.detail.as_str()), ("Bundesgasse", "3011 Bern"));
    // Positioned at a house in the middle of the street, not at an end.
    assert!(s.pos.dist_m(&ll(46.9462, 7.4422)) < 150.0, "{:?}", s.pos);
    // One entry per street and locality.
    let streets: Vec<Hit> = ix.search("bahnhofstrasse", None, 10).into_iter().filter(|h| h.kind == HitKind::Address).collect();
    let mut towns: Vec<&str> = streets.iter().map(|h| h.detail.as_str()).collect();
    towns.sort();
    assert_eq!(towns, ["2502 Biel/Bienne", "3600 Thun", "8001 Zürich"]);
    // A number the street does not have: the street is offered instead.
    assert_eq!(first(&ix, "bundesgasse 999").name, "Bundesgasse");
    // A street known only from a named way.
    let z = first(&ix, "zytgloggelaube");
    assert_eq!((z.kind, z.detail.as_str()), (HitKind::Address, "3011 Bern"));
}

#[test]
fn missing_town_and_postcode_are_inherited() {
    let ix = world();
    assert_eq!(first(&ix, "bundesgasse 42").detail, "3011 Bern");
    assert_eq!(first(&ix, "schauplatzgasse 9").detail, "3011 Bern");
    assert_eq!(first(&ix, "schauplatzgasse 11").detail, "3011 Bern");
}

#[test]
fn typos() {
    let ix = world();
    for q in ["hirschengrabn", "hirschengrabenn", "hirschengarben", "hirschengrabem", "xirschengraben", "hirshengraben"] {
        assert_eq!(first(&ix, q).name, "Bern, Hirschengraben", "{q}");
    }
    assert_eq!(first(&ix, "zurihc hb").name, "Zürich HB");
    assert_eq!(first(&ix, "bundesgase 3 bern").name, "Bundesgasse 3");
    assert_eq!(first(&ix, "zytgloge").name, "Zytglogge");
    // A typo, and the word is not finished either.
    assert_eq!(first(&ix, "hirshengr").name, "Bern, Hirschengraben");
    // A correct query is not widened: nothing else is called Bellinzona.
    assert_eq!(names(&ix.search("bellinzona", None, 5)), ["Bellinzona"]);
    // The corrected match ranks below a real one.
    let exact = first(&ix, "hirschengraben").score;
    let fuzzy = first(&ix, "hirschengrabn").score;
    assert!(fuzzy < exact);
}

#[test]
fn proximity() {
    let ix = world();
    let near_bern = Some(ll(BERN.0, BERN.1));
    let near_zurich = Some(ll(ZURICH.0, ZURICH.1));
    assert_eq!(ix.search("coop", near_bern, 3)[0].detail, "Supermarket · Bern");
    assert_eq!(ix.search("coop", near_zurich, 3)[0].detail, "Supermarket · Zürich");
    assert_eq!(ix.search("coop", near_bern, 3).len(), 3);
    assert_eq!(ix.search("bahnhofstrasse 10", near_zurich, 3)[0].detail, "8001 Zürich");
    assert_eq!(ix.search("bahnhofstrasse 10", Some(ll(47.1340, 7.2440)), 3)[0].detail, "2502 Biel/Bienne");
    assert_eq!(ix.search("bundesplatz", near_bern, 3)[0].name, "Bern, Bundesplatz");
    let b = ix.search("bahnhof", near_bern, 3);
    assert!(names(&b)[..2].contains(&"Bern") && names(&b)[..2].contains(&"Bern, Bahnhof"), "{:?}", names(&b));
    // Being close does not bury an exact name elsewhere.
    assert_eq!(ix.search("bern", near_zurich, 3)[0].name, "Bern");
    assert_eq!(ix.search("genève", near_zurich, 3)[0].name, "Genève");
    // A one-letter query prefers what is around: the stop at Zürich's
    // Bahnhofstrasse before Bern and Basel.
    assert_eq!(ix.search("b", near_zurich, 5)[0].name, "Zürich, Bahnhofstrasse/HB");
    assert_eq!(ix.search("b", None, 5)[0].name, "Bern");
}

#[test]
fn resolve_returns_the_same_hit() {
    let ix = world();
    let mut seen = 0;
    for q in ["bern", "zurich hb", "bundesgasse 3", "bundesgasse", "coop", "zytglogge", "bahnhofstrasse 10", "gurten", "b", "wabern", "zytgloggelaube"] {
        for h in ix.search(q, None, 8) {
            let r = ix.resolve(&h.id).unwrap_or_else(|| panic!("resolve {}", h.id));
            assert_eq!((r.kind, &r.id, &r.name, &r.detail, r.pos, r.station), (h.kind, &h.id, &h.name, &h.detail, h.pos, h.station), "{q}");
            seen += 1;
        }
    }
    assert!(seen > 30);
    for bad in ["", "st:", "st:nope", "poi:", "poi:x", "poi:999999", "poi:81", "addr:", "addr:-1", "addr:99999998", "addr:99999999", "coord:1,2", "bern"] {
        assert!(ix.resolve(bad).is_none(), "{bad}");
    }
}

#[test]
fn reverse() {
    let ix = world();
    // On top of a house.
    let h = ix.reverse(ll(46.94622, 7.43862)).expect("house");
    assert_eq!((h.kind, h.name.as_str(), h.detail.as_str()), (HitKind::Address, "Bundesgasse 3", "3011 Bern"));
    assert!(h.score < 10.0);
    assert_eq!(ix.resolve(&h.id).map(|r| r.name), Some("Bundesgasse 3".to_string()));
    // 80 m from the nearest house, but on a named street.
    let s = ix.reverse(ll(46.9479, 7.4490)).expect("street");
    assert_eq!((s.name.as_str(), s.detail.as_str()), ("Zytgloggelaube", "3011 Bern"));
    // Open country: the nearest named place.
    let g = ix.reverse(ll(46.9180, 7.4440)).expect("place");
    assert_eq!(g.name, "Gurten");
    let w = ix.reverse(ll(46.9300, 7.4500)).expect("place");
    assert_eq!(w.name, "Wabern");
    // Far from everything.
    assert!(ix.reverse(ll(45.0, 12.0)).is_none());
    assert!(ix.reverse(LatLon::NONE).is_none());
}

#[test]
fn survives_the_cache_file() {
    let ix = world();
    let path = std::path::Path::new(env!("CARGO_TARGET_TMPDIR")).join("search-test.bin");
    kante_search::save(&path, &ix).unwrap();
    let back = kante_search::load(&path).unwrap();
    std::fs::remove_file(&path).ok();
    assert!(back.has_tags());
    let bern = ll(BERN.0, BERN.1);
    let kinds = |ix: &SearchIndex| names(&ix.search_tags(&["amenity:restaurant", "amenity:atm"], "", bern, None, 1500.0, 10)).join("|");
    assert_eq!(kinds(&back), kinds(&ix));
    assert_eq!(back.feed_version(), "test-feed");
    assert_eq!(back.station_count(), 17);
    for q in ["bern", "bundesgasse 3 bern", "coop", "hirschengrabn"] {
        assert_eq!(names(&back.search(q, None, 5)), names(&ix.search(q, None, 5)));
    }
    let st = back.stats();
    assert_eq!((st.stations, st.places, st.houses), (17, 19, 53));
    assert_eq!(back.search("da mario", None, 1)[0].info, ix.search("da mario", None, 1)[0].info);
    // Bundesgasse, Schauplatzgasse, Kornhausplatz, Bahnhofstrasse ×3, Mont-Blanc, 23-Juin, Zytgloggelaube.
    assert_eq!(st.streets, 9);
}

#[test]
fn stations_only_and_empty() {
    let tt = tt_with_stations("", &[("1", "Bern", BERN.0, BERN.1, 5, true), ("2", "", 0.0, 0.0, 1, true)]);
    let ix = kante_search::build(&tt, &[], None).unwrap();
    assert_eq!(names(&ix.search("ber", None, 5)), ["Bern"]);
    assert!(ix.reverse(ll(BERN.0, BERN.1)).is_none());
    assert!(ix.resolve("st:2").is_none());
    let empty = kante_search::build(&Timetable::default(), &[], None).unwrap();
    assert!(empty.search("bern", None, 5).is_empty());
    assert!(empty.reverse(ll(BERN.0, BERN.1)).is_none());
    assert!(empty.resolve("st:1").is_none());
    assert!(SearchIndex::default().search("bern", Some(ll(BERN.0, BERN.1)), 5).is_empty());
    assert!(SearchIndex::default().reverse(ll(BERN.0, BERN.1)).is_none());
}

#[test]
fn hostile_input() {
    let ix = world();
    let long = "bern ".repeat(5000);
    for q in ["\u{0}\u{1f}", "'''", "💥💥💥 bern", "a b c d e f g h i j k l m n o p", "99999999999999999999 bern", "bundesgasse 99999", long.as_str(), "ßßßß", "ǅǅ", "bern\u{1f}x"] {
        let _ = ix.search(q, Some(ll(BERN.0, BERN.1)), 10);
        let _ = ix.search(q, None, 10);
    }
    for id in ["addr:18446744073709551615", "poi:18446744073709551615", "addr:18446744073709551616"] {
        assert!(ix.resolve(id).is_none());
    }
    let _ = ix.reverse(LatLon { lat: i32::MAX, lon: i32::MIN + 1 });
    let _ = ix.search("bern", Some(LatLon { lat: i32::MAX, lon: i32::MAX }), 5);
}

#[test]
fn places_by_what_they_serve() {
    let ix = world();
    let bern = Some(ll(BERN.0, BERN.1));
    let zurich = Some(ll(ZURICH.0, ZURICH.1));
    // The pizzeria near you first, the other one too.
    assert_eq!(names(&ix.search("pizza", bern, 5)), ["Da Mario", "Napoli"]);
    assert_eq!(names(&ix.search("pizza", zurich, 5)), ["Napoli", "Da Mario"]);
    assert_eq!(first(&ix, "pizzeria zürich").name, "Napoli");
    assert_eq!(first(&ix, "sushi").name, "Sakura");
    assert_eq!(first(&ix, "japanisch").name, "Sakura");
    assert_eq!(first(&ix, "vegan").name, "Tibits");
    // the category's own name, in words
    assert_eq!(first(&ix, "fast food").name, "McDonald's");
    // A category word finds every restaurant, nearest first.
    let found = ix.search("restaurant", bern, 10);
    let near = names(&found);
    assert_eq!(&near[..3], ["Tibits", "Da Mario", "Sakura"]);
    assert!(near.contains(&"Napoli"));
    // A short prefix is not yet a cuisine ("pi" is not "pizza").
    assert!(!names(&ix.search("pi", bern, 10)).contains(&"Da Mario"));
}

#[test]
fn places_carry_icon_category_and_details() {
    let ix = world();
    let h = first(&ix, "da mario");
    assert_eq!((h.kind, h.icon.as_str(), h.category.as_str()), (HitKind::Poi, "restaurant", "Restaurant"));
    let info = h.info.as_deref().expect("details");
    assert_eq!(info.cuisine, "Italian, Pizza");
    assert_eq!(info.website, "https://damario.example");
    assert_eq!(info.opening_hours, "Mo-Sa 11:00-23:00");
    assert!(info.image.is_empty());
    // the same details from its id, and from a search near by
    assert_eq!(ix.resolve(&h.id).and_then(|r| r.info).as_deref(), Some(info));
    let s = first(&ix, "sakura");
    assert_eq!(s.info.as_ref().map(|i| (i.image.as_str(), i.wikidata.as_str())), Some(("https://commons.wikimedia.org/wiki/Special:FilePath/Sakura.jpg?width=400", "Q4242")));
    // a place without details has none
    assert!(first(&ix, "zytglogge").info.is_none());
    assert_eq!(first(&ix, "zytglogge").icon, "sight");
    assert_eq!(first(&ix, "dr noyer").icon, "pharmacy");
    assert_eq!(first(&ix, "gurten").icon, "mountain");
    assert_eq!(first(&ix, "wabern").icon, "village");
    assert_eq!(first(&ix, "zürich hb").icon, "station");
    assert_eq!(first(&ix, "bundesgasse 3").icon, "address");
    let other = ix.search("coop", None, 5);
    assert!(other.iter().all(|h| h.icon == "grocery" && h.category == "Supermarket" && h.info.is_none()));
}

#[test]
fn places_by_kind_nearest_first() {
    let ix = world();
    let bern = ll(BERN.0, BERN.1);
    let restaurants = ix.search_tags(&["amenity:restaurant"], "", bern, None, 1500.0, 10);
    assert_eq!(names(&restaurants), ["Tibits", "Da Mario", "Sakura"]);
    assert!(restaurants.windows(2).all(|w| w[0].score <= w[1].score), "nearest first, score = metres");
    assert!(restaurants.iter().all(|h| h.tag == "amenity:restaurant"));
    // further out, or anywhere in a box: Zürich's too
    let ch = kante_core::BBox::from_deg(45.8, 5.9, 47.9, 10.5);
    assert_eq!(names(&ix.search_tags(&["amenity:restaurant"], "", bern, Some(ch), 1500.0, 10)), ["Tibits", "Da Mario", "Sakura", "Napoli"]);
    // a hotel's restaurant is found as either, and says which was asked
    let hotels = ix.search_tags(&["tourism:hotel"], "", bern, None, 1500.0, 10);
    assert_eq!((names(&hotels), hotels[0].tag.as_str()), (vec!["Sakura"], "tourism:hotel"));
    // narrowed by name, or by what they serve (typed in full)
    assert_eq!(names(&ix.search_tags(&["amenity:restaurant"], "da", bern, None, 1500.0, 10)), ["Da Mario"]);
    assert_eq!(names(&ix.search_tags(&["amenity:restaurant"], "pizza", bern, Some(ch), 1500.0, 10)), ["Da Mario", "Napoli"]);
    assert!(ix.search_tags(&["amenity:restaurant"], "pizz", bern, None, 1500.0, 10).is_empty());
    // several kinds at once; unknown ones find nothing; a limit is kept
    assert_eq!(names(&ix.search_tags(&["amenity:pharmacy", "shop:chemist", "amenity:nothing"], "", bern, None, 1500.0, 10)), ["Dr. Noyer"]);
    assert_eq!(ix.search_tags(&["amenity:restaurant"], "", bern, None, 1500.0, 2).len(), 2);
    assert!(ix.search_tags(&["amenity:nothing"], "", bern, None, 1500.0, 10).is_empty());
    assert!(ix.search_tags(&["amenity:restaurant"], "", LatLon::NONE, None, 1500.0, 10).is_empty());
}

#[test]
fn places_without_a_name_are_found_by_kind_only() {
    let ix = world();
    let bern = ll(BERN.0, BERN.1);
    let atm = ix.search_tags(&["amenity:atm"], "", bern, None, 1500.0, 10);
    assert_eq!(atm.len(), 1);
    let a = &atm[0];
    assert_eq!((a.name.as_str(), a.category.as_str(), a.icon.as_str(), a.tag.as_str()), ("Cash machine (UBS)", "Cash machine", "bank", "amenity:atm"));
    assert_eq!(a.detail, "Cash machine · Bern");
    assert_eq!(a.info.as_ref().map(|i| i.wheelchair.as_str()), Some("yes"));
    assert_eq!(ix.resolve(&a.id).map(|h| h.name), Some("Cash machine (UBS)".to_string()));
    let wc = ix.search_tags(&["amenity:toilets"], "", bern, None, 1500.0, 10);
    assert_eq!((wc[0].name.as_str(), wc[0].detail.as_str()), ("WC Bahnhof", "Toilets · Bahnhofplatz 1, Bern"));
    assert_eq!(names(&ix.search_tags(&["amenity:parking"], "", bern, None, 1500.0, 10)), ["Car park"]);
    assert_eq!(names(&ix.search_tags(&["amenity:atm"], "ubs", bern, None, 1500.0, 10)), ["Cash machine (UBS)"]);
    // never by text: the type-ahead is as it was
    for q in ["wc", "wc bahnhof", "ubs", "cash machine", "car park", "toilets"] {
        assert!(ix.search(q, Some(bern), 10).iter().all(|h| h.category != "Toilets" && h.category != "Cash machine" && h.name != "Car park"), "{q}");
    }
    assert_eq!(ix.stats().places, 19);
}

#[test]
fn places_carry_prominence_and_tag() {
    let ix = world();
    let m = first(&ix, "da mario");
    // website 1.5 + hours 1 + 12 tags 1.2 = 3.7, the app's score
    assert_eq!((m.prominence, m.tag.as_str()), (Some(37), "amenity:restaurant"));
    // Wikidata 3 + a photo 2 + 8 tags 0.8 = 5.8
    assert_eq!(first(&ix, "sakura").prominence, Some(58));
    assert_eq!(first(&ix, "zytglogge").prominence, Some(0));
    assert_eq!(first(&ix, "zytglogge").tag, "");
    assert_eq!((first(&ix, "bern hb").prominence, first(&ix, "bundesgasse 3").prominence), (None, None));
}

#[test]
fn reverse_names_the_place_under_the_pin() {
    let ix = world();
    // 10 m from the pharmacy: the pharmacy, with how far it is
    let p = ix.reverse(ll(46.94818, 7.43768)).expect("place");
    assert_eq!((p.name.as_str(), p.kind), ("Dr. Noyer", HitKind::Poi));
    assert!(p.score > 5.0 && p.score < 30.0, "{}", p.score);
    // before the house beside it (Bundesgasse 31, 22 m away)
    assert_eq!(ix.reverse(ll(46.9464, 7.4442)).map(|h| h.name), Some("Bundeshaus".to_string()));
    // but not before a house nearer than it (Bundesgasse 31 at 6 m, the Bundeshaus 28 m away)
    assert_eq!(ix.reverse(ll(46.94625, 7.4442)).map(|h| h.name), Some("Bundesgasse 31".to_string()));
    // a town is not a place one is at: its streets and houses come first
    let h = ix.reverse(ll(46.94622, 7.43862)).expect("house");
    assert_eq!(h.name, "Bundesgasse 3");
}


#[test]
fn a_pin_is_not_named_after_a_postcode_or_a_gazetteer_name() {
    let tt = Timetable { feed_version: "test-feed".into(), ..Timetable::default() };
    let mut raw = RawData::default();
    // the directory's postcode and a swissNAMES3D name sit where most of the addresses are: on a house
    let pc = ll(46.94816, 7.44848);
    raw.add_addr("Kramgasse", "49", "3011", "Bern", ll(46.94818, 7.44850));
    raw.add_poi("3011", "", "Postcode", 40, CLASS_POI, "3011", "Bern", pc, (2 << 60) | 3);
    raw.add_poi("Altstadt", "", "Building", 30, CLASS_POI, "", "", ll(46.94817, 7.44849), (1 << 60) | 7);
    // a shop 15 m away
    raw.add_poi("Buchhandlung", "", "Books", 30, CLASS_POI, "3011", "Bern", ll(46.94830, 7.44848), 8);
    raw.add_poi_tags("shop:books", 5);
    // and, away from the houses, another postcode right beside a café 12 m away
    let pc2 = ll(46.9600, 7.4600);
    raw.add_poi("3014", "", "Postcode", 40, CLASS_POI, "3014", "Bern", pc2, (2 << 60) | 7);
    raw.add_poi("Café Lorraine", "", "Café", 30, CLASS_POI, "3014", "Bern", ll(46.96011, 7.4600), 12);
    raw.add_poi_tags("amenity:cafe", 5);
    let ix = build_from_raw(&tt, &raw);
    assert!(ix.has_tags());
    let h = ix.reverse(pc).expect("house");
    assert_eq!((h.name.as_str(), h.kind), ("Kramgasse 49", HitKind::Address));
    let c = ix.reverse(pc2).expect("café");
    assert_eq!(c.name, "Café Lorraine");
    assert!(c.score > 8.0 && c.score < 16.0, "{}", c.score);
}

/// Liechtenstein and the north-east: towns typed in full, and a country's name after a place.
fn east() -> SearchIndex {
    let tt = tt_with_stations(
        "test-feed",
        &[
            ("8506131", "Eschenz", 47.6454, 8.8766, 1_500, true),
            ("8502022", "Eschenbach LU", 47.1324, 8.3228, 1_400, true),
            ("8509613", "Eschen, Dorfplatz", 47.2123, 9.5239, 300, false),
            ("8503135", "Steg", 47.3539, 8.9324, 2_500, true),
            ("8501603", "Gampel-Steg", 46.3065, 7.7476, 2_200, true),
            ("8509627", "Steg FL, Tunnel", 47.1138, 9.5717, 100, false),
            ("8574362", "Planken, Schulhaus", 47.1857, 9.5458, 100, false),
        ],
    );
    let mut raw = RawData::default();
    raw.add_poi("Eschen", "", "Village", 52, CLASS_PLACE_MINOR, "9492", "Eschen", ll(47.2126, 9.5233), 4);
    raw.add_poi("Eschenberg", "", "Peak", 55, CLASS_NATURE, "", "Winterthur", ll(47.4813, 8.7353), 8);
    raw.add_poi("Eschenbergturm", "", "Viewpoint", 52, CLASS_POI, "", "Winterthur", ll(47.4811, 8.7349), 12);
    raw.add_poi("Steg", "", "Village", 52, CLASS_PLACE_MINOR, "9497", "Triesenberg", ll(47.1126, 9.5767), 16);
    raw.add_poi("Steg", "", "Hamlet", 40, CLASS_PLACE_MINOR, "3616", "Schwarzenegg", ll(46.7881, 7.7238), 20);
    raw.add_poi("Planken", "", "Village", 52, CLASS_PLACE_MINOR, "9498", "Planken", ll(47.1859, 9.5452), 24);
    raw.add_poi("Liechtensteinisches Landesspital", "", "Hospital", 60, CLASS_POI, "9490", "Vaduz", ll(47.1347, 9.5227), 28);
    raw.add_poi("Kunstmuseum Liechtenstein", "", "Museum", 60, CLASS_POI, "9490", "Vaduz", ll(47.1395, 9.5221), 32);
    raw.add_poi("Kunst Museum Winterthur", "", "Museum", 60, CLASS_POI, "8400", "Winterthur", ll(47.5016, 8.7304), 36);
    // the building address register numbers a house's outbuildings after it: 11.1 is a garage of number 11
    raw.add_addr("Erlenring", "11", "8400", "Winterthur", ll(47.5000, 8.7400));
    raw.add_addr("Erlenring", "11.1", "8400", "Winterthur", ll(47.5000, 8.7403));
    raw.add_addr("Erlenring", "13", "8400", "Winterthur", ll(47.5000, 8.7410));
    build_from_raw(&tt, &raw)
}
const WINTERTHUR: (f64, f64) = (47.4977, 8.7394);

#[test]
fn a_town_typed_in_full_before_what_only_begins_with_it() {
    let ix = east();
    let w = Some(ll(WINTERTHUR.0, WINTERTHUR.1));
    // the village of Eschen before the Eschenberg next to the map, and its stop after it
    let eschen = ix.search("Eschen", w, 5);
    assert_eq!((eschen[0].name.as_str(), eschen[0].detail.as_str()), ("Eschen", "Village · 9492"), "{:?}", names(&eschen));
    assert!(names(&eschen).contains(&"Eschenberg"));
    // a station of that very name stays first; the village before the rest, the hamlet of that name not
    let steg = ix.search("steg", w, 4);
    assert_eq!(names(&steg)[..2], ["Steg", "Steg"], "{steg:?}");
    assert_eq!((steg[0].kind, steg[1].detail.as_str()), (HitKind::Station, "Village · 9497 Triesenberg"));
    assert_ne!(steg[2].detail, "Hamlet · 3616 Schwarzenegg");
    // not while typing on: "esch" is not a whole name
    assert_eq!(first(&ix, "esch").name, "Eschenz");
}

#[test]
fn a_country_named_after_a_place_says_where() {
    let ix = east();
    let w = Some(ll(WINTERTHUR.0, WINTERTHUR.1));
    let top = |q: &str| ix.search(q, w, 3).into_iter().next().map(|h| (h.name, h.detail)).unwrap_or_default();
    assert_eq!(top("steg liechtenstein"), ("Steg".to_string(), "Village · 9497 Triesenberg".to_string()));
    assert_eq!(top("Steg, Liechtenstein").0, "Steg");
    // Planken and its stop (which rank among it as a town's stops do), as for "planken" alone
    let planken = |q: &str| names(&ix.search(q, w, 2)).iter().map(|n| n.to_string()).collect::<Vec<_>>();
    assert_eq!(planken("planken liechtenstein"), planken("planken"));
    assert_eq!(planken("planken liechtens"), planken("planken"));
    assert!(planken("planken").contains(&"Planken".to_string()));
    assert_eq!(top("eschen fürstentum liechtenstein").0, "Eschen");
    // a name with the country's in it is still found by it
    assert_eq!(top("kunstmuseum liechtenstein").0, "Kunstmuseum Liechtenstein");
    assert_eq!(top("liechtensteinisches landesspital").0, "Liechtensteinisches Landesspital");
    // and Switzerland's: what is in Liechtenstein ranks as if far away
    let steg = ix.search("steg schweiz", w, 3);
    assert_eq!((steg[0].name.as_str(), steg[0].kind), ("Steg", HitKind::Station));
    assert_eq!(names(&steg)[1..], ["Gampel-Steg", "Steg"], "{steg:?}"); // (Liechtenstein's last)
    // the country alone is a name like any other
    assert_eq!(top("liechtenstein").0, "Liechtensteinisches Landesspital");
}

#[test]
fn an_outbuilding_is_named_as_its_house() {
    let ix = east();
    let garage = ix.reverse(ll(47.5000, 8.74032)).unwrap();
    assert_eq!((garage.name.as_str(), garage.detail.as_str()), ("Erlenring 11", "8400 Winterthur"));
    // its own position all the same, and found once when the number is typed
    assert!(garage.pos.dist_m(&ll(47.5000, 8.7403)) < 1.0);
    let found = ix.search("erlenring 11", None, 5);
    assert_eq!(names(&found).iter().filter(|n| **n == "Erlenring 11").count(), 1, "{:?}", names(&found));
    assert_eq!(first(&ix, "erlenring 11").pos, ll(47.5000, 8.7400));
}

#[test]
fn places_by_kind_with_the_named_ones_a_little_farther() {
    let tt = Timetable { feed_version: "test-feed".into(), ..Timetable::default() };
    let mut raw = RawData::default();
    let bern = ll(BERN.0, BERN.1);
    // five cash machines without a name next to the station, a bank's 600 m away, another's 900 m
    for i in 0..5u64 {
        raw.add_tag_only("", "", "Cash machine", "amenity:atm", "", "", ll(BERN.0 + 0.0004 * i as f64, BERN.1), 100 + 4 * i, &PoiInfo::default());
    }
    raw.add_tag_only("Bancomat BCBE", "", "Cash machine", "amenity:atm", "", "", ll(BERN.0 + 0.0054, BERN.1), 200, &PoiInfo::default());
    raw.add_tag_only("Postomat", "", "Cash machine", "amenity:atm", "", "", ll(BERN.0 + 0.0081, BERN.1), 204, &PoiInfo::default());
    let ix = build_from_raw(&tt, &raw);
    let atm = |limit, named| ix.search_tags_named(&["amenity:atm"], "", bern, None, 1500.0, limit, named);
    assert_eq!(atm(3, 0).len(), 3);
    assert!(atm(3, 0).iter().all(|h| h.name == "Cash machine"));
    // the three nearest, then the nearest with a name until one has one
    assert_eq!(names(&atm(3, 1)), ["Cash machine", "Cash machine", "Cash machine", "Bancomat BCBE"]);
    assert_eq!(names(&atm(3, 2))[3..], ["Bancomat BCBE", "Postomat"]);
    // named ones among the nearest count
    assert_eq!(atm(7, 2).len(), 7);
    assert_eq!(atm(7, 5).len(), 7);
    assert_eq!(ix.search_tags(&["amenity:atm"], "", bern, None, 1500.0, 3).len(), 3);
}

#[test]
fn pictures_listed_as_a_source_only_when_the_cache_has_every_item() {
    let tt = tt_with_stations("test-feed", &[("8507000", "Bern", BERN.0, BERN.1, 10_000, true)]);
    let dir = std::env::temp_dir().join(format!("kante-search-pictures-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("pictures.tsv");
    std::fs::write(&path, "qid\tp18\tp154\tfetched\nQ1\tZytglogge Bern.jpg\t\t2026-12-01\n").unwrap();
    let off = kante_search::Official::default();
    let build = |p: Option<&std::path::Path>| kante_search::build_with(&tt, &[], None, &off, p, &mut |_| {}).unwrap();
    // no place names an item the cache lacks (here none at all): every picture is in, clients need not ask Wikidata
    assert!(build(Some(&path)).sources().iter().any(|s| s == "pictures"));
    // without the cache they must (a cache lacking an item a place names: `pictures::missing`)
    assert!(!build(None).sources().iter().any(|s| s == "pictures"));
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn a_box_is_applied_before_the_best_are_taken() {
    let ix = world();
    // "bundesplatz": Luzern's ranks first; a box round Bern still finds Bern's with a limit of one
    let all = ix.search("bundesplatz", None, 1);
    assert_eq!(all[0].name, "Luzern, Bundesplatz");
    let bern = kante_core::BBox::from_deg(46.94, 7.43, 46.95, 7.45);
    let inside = ix.search_within("bundesplatz", None, Some(bern), 1);
    assert_eq!(inside.len(), 1);
    assert_eq!(inside[0].name, "Bern, Bundesplatz");
    // nothing that matches lies inside: nothing
    let nowhere = kante_core::BBox::from_deg(45.9, 6.0, 46.0, 6.1);
    assert!(ix.search_within("bundesplatz", None, Some(nowhere), 5).is_empty());
}

#[test]
fn a_stop_name_after_a_town_with_a_repeated_word() {
    // The town part "St. Gallen St. Fiden" repeats "st", which the index keeps once: the stop's own
    // name "Neudorf" must still count as the part after the town, as it does without the repeat.
    let tt = tt_with_stations(
        "test-feed",
        &[
            ("8589001", "St. Gallen St. Fiden, Neudorf", 47.43, 9.40, 300, false),
            ("8589002", "St. Gallen Fiden, Neudorf", 47.44, 9.41, 300, false),
        ],
    );
    let ix = build_from_raw(&tt, &RawData::default());
    for q in ["neudorf", "neudo", "fiden neudorf"] {
        let h = ix.search(q, None, 5);
        assert_eq!(h.len(), 2, "{q}: {:?}", names(&h));
        assert_eq!(h[0].score, h[1].score, "{q}: {h:?}");
    }
}

#[test]
fn a_house_number_zero_offers_no_other_numbers() {
    let ix = world();
    // No Swiss house number starts with 0: "0" is not the start of 1…40.
    for q in ["bundesgasse 0", "bundesgasse 00", "bundesgasse 03"] {
        let h = ix.search(q, None, 10);
        assert!(h.iter().all(|h| !h.name.starts_with("Bundesgasse ") || !h.name["Bundesgasse ".len()..].starts_with(|c: char| c.is_ascii_digit())), "{q}: {:?}", names(&h));
    }
}

#[test]
fn a_towns_main_station_before_its_other_stops_nearer_the_map() {
    let tt = tt_with_stations(
        "test-feed",
        &[
            ("8014441", "Lörrach Hbf", 47.6142, 7.6627, 1_800, true),
            ("8014445", "Lörrach-Stetten", 47.5994, 7.6514, 900, true),
            ("8014443", "Lörrach Museum/Burghof", 47.6155, 7.6667, 600, true),
            ("8014447", "Lörrach-Haagen/Messe", 47.6378, 7.6829, 700, true),
        ],
    );
    let ix = build_from_raw(&tt, &RawData::default());
    // typed from Basel, nearer Stetten: the main station first all the same
    let basel = Some(ll(47.5596, 7.5886));
    let l = ix.search("lörrach", basel, 4);
    assert_eq!(names(&l)[0], "Lörrach Hbf", "{:?}", names(&l));
    assert_eq!(l.len(), 4);
    // the town's other stops keep their order, and one asked for by name is still first
    assert_eq!(first(&ix, "lörrach stetten").name, "Lörrach-Stetten");
    let next_to_stetten = Some(ll(47.5994, 7.6514));
    assert_eq!(ix.search("lörrach", next_to_stetten, 4)[0].name, "Lörrach Hbf");
}

#[test]
fn dach_names_and_addresses() {
    use kante_search::{build_from_raw_with, Official};
    let tt = tt_with_stations(
        "",
        &[
            ("de:11000:1", "Berlin Hbf", 52.525, 13.369, 50, true),
            ("de:09162:2", "München Hbf (tief)", 48.14, 11.56, 50, true),
            ("at:49:1", "Wien Hauptbahnhof", 48.185, 16.376, 50, true),
            ("de:123:4", "Neustadt Bf", 51.1, 13.7, 50, true),
            ("at:123:4", "Neustadt Bhf", 47.8, 16.2, 50, true),
        ],
    );
    let mut off = Official::for_region(
        &DE,
        kante_core::BBox::from_deg(47., 5., 55., 16.),
    );
    let dresden = ll(51.05, 13.73);
    off.add_address(
        "Große Straße",
        "2",
        "01067",
        "Dresden",
        "Dresden",
        "DE-SN",
        dresden,
    );
    let ix = build_from_raw_with(&tt, RawData::default(), &off, &mut |_| {});
    for (q, name) in [
        ("grosse str. 2 01067", "Große Straße 2"),
        ("große strasse 2 sachsen", "Große Straße 2"),
        ("berlin hauptbahnhof", "Berlin Hbf"),
        ("muenchen hbf tief", "München Hbf (tief)"),
        ("munich hauptbahnhof", "München Hbf (tief)"),
        ("vienna hbf", "Wien Hauptbahnhof"),
        ("neustadt bahnhof deutschland", "Neustadt Bf"),
        ("neustadt bahnhof oesterreich", "Neustadt Bhf"),
    ] {
        assert_eq!(
            ix.search(q, None, 3).first().map(|h| h.name.as_str()),
            Some(name),
            "{q}"
        );
    }
    assert_eq!(ix.search("01067", None, 1)[0].name, "01067");
    assert_eq!(ix.reverse(dresden).unwrap().detail, "01067 Dresden");
}

#[test]
fn common_street_still_finds_the_last_village() {
    let mut raw = RawData::default();
    for i in 0..13_000 {
        let p = ll(48. + (i / 200) as f64 * 0.02, 7. + (i % 200) as f64 * 0.02);
        raw.add_addr("Bahnhofstraße", "3", "12345", &format!("Dorf{i}"), p);
    }
    let p = ll(53.076, 8.807);
    raw.add_addr("Bahnhofstraße", "3", "28195", "Bremen", p);
    let ix = build_from_raw(&Timetable::default(), &raw);
    for q in ["bahnhofstrasse", "bahnhofstr. 3", "bahnhofstraße 3 28195"] {
        let hits = ix.search(q, Some(p), 3);
        assert!(hits.iter().any(|h| h.pos == p), "{q}: {hits:?}");
    }
}

#[test]
fn split_cache_roundtrip_and_timetable_refresh() {
    use kante_search::{save_places, save_stations, load, Official, PLACES_FILE, build_from_raw_with};
    let dir = std::path::Path::new(env!("CARGO_TARGET_TMPDIR")).join(format!("parts-{}", std::process::id()));
    let stations = dir.join("search.bin");
    let places = dir.join(PLACES_FILE);
    let at = ll(48.2, 16.37);
    let de = ll(52.51, 13.4);
    save_places(&places, 2, |i| {
        let (region, pos, pc, state) = if i == 0 { (&DE, de, "10115", "DE-BE") } else { (&AT, at, "1010", "AT-9") };
        let mut raw = RawData::default();
        raw.add_poi("Stern", "", "Pharmacy", 40, CLASS_POI, pc, "Neustadt", pos, 4 + 4 * i as u64);
        raw.add_poi_tags("amenity:pharmacy", 10);
        let mut off = Official::for_region(region, kante_core::BBox::around(pos, 10000.));
        off.add_address("Dorfstraße", "5", pc, "Neustadt", "", state, ll(pos.lat_deg() + 0.001, pos.lon_deg()));
        Ok(build_from_raw_with(&Timetable::default(), raw, &off, &mut |_| {}))
    }).unwrap();
    let original = std::fs::read(&places).unwrap();
    for name in ["Altstadt", "Altstadt Hbf"] {
        let tt = tt_with_stations("", &[("de:1:2", name, 52.51, 13.4, 100, true)]);
        save_stations(&stations, &tt).unwrap();
        let ix = load(&stations).unwrap();
        assert_eq!(ix.search("Altstadt", None, 1)[0].name, name);
        assert!(ix.covers("de") && ix.covers("at") && !ix.covers("ch"));
        assert!(ix.search_within("Stern", None, Some(kante_core::BBox::around(ll(47., 8.), 500.)), 3).is_empty());
        assert_eq!(ix.search("Stern Österreich", None, 1)[0].pos, at);
        assert_eq!(ix.search("Stern Deutschland", None, 1)[0].pos, de);
        for pos in [de, at] {
            assert_eq!(ix.search_tags(&["amenity:pharmacy"], "", pos, None, 500., 3)[0].pos, pos);
            assert_eq!(ix.reverse(pos).unwrap().pos, pos);
            let h = &ix.search("Dorfstr. 5", Some(pos), 1)[0];
            assert!(h.pos.dist_m(&pos) < 200.);
            assert_eq!(ix.resolve(&h.id).unwrap().pos, h.pos);
        }
    }
    assert_eq!(std::fs::read(&places).unwrap(), original);
    for p in [places, stations] {
        std::fs::remove_file(p).unwrap();
    }
    std::fs::remove_dir(dir).unwrap();
}

#[test]
fn different_postcodes_keep_same_named_streets_apart() {
    use kante_search::{build_from_raw_with, Official};
    let mut raw = RawData::default();
    let p = ll(53.080, 8.804);
    raw.add_addr("Hauptstraße", "4", "28195", "Neustadt", p);
    raw.add_addr("Hauptstraße", "4", "01099", "Neustadt", ll(51.07, 13.75));
    let off = Official::for_region(&DE, kante_core::BBox::from_deg(47., 5., 55., 16.));
    let ix = build_from_raw_with(&Timetable::default(), raw, &off, &mut |_| {});
    assert_eq!(ix.search("Hauptstr. 4 01099", Some(p), 1)[0].detail, "01099 Neustadt");
}

#[test]
fn house_merge_radius_is_independent_of_postcode_splitting_and_country() {
    use kante_core::region::{Region, SearchPolicy};
    use kante_search::{build_from_raw_with, Official};
    static SMALL_RADIUS: Region = Region {
        search_policy: SearchPolicy { house_merge_m: 50., ..SearchPolicy::DEFAULT },
        ..CH
    };

    // Two points on one street, about 67 metres apart.
    for (region, expected) in [(&CH, 1), (&SMALL_RADIUS, 2)] {
        let p = ll(47.0, 8.0);
        let mut raw = RawData::default();
        raw.add_addr("Dorfstrasse", "3", "6000", "Dorf", p);
        raw.add_addr("Dorfstrasse", "3", "6000", "Dorf", ll(47.0006, 8.0));
        let off = Official::for_region(region, kante_core::BBox::around(p, 500.));
        let ix = build_from_raw_with(&Timetable::default(), raw, &off, &mut |_| {});
        assert_eq!(ix.stats().houses, expected);
    }
}

#[test]
fn house_coordinates_without_postcodes_keep_osm_postcode() {
    use kante_search::{build_from_raw_with, Official};
    let mut raw = RawData::default();
    let p = ll(51.22, 6.77);
    raw.add_addr("Hauptstraße", "4", "40213", "Düsseldorf", p);
    let mut off = Official::for_region(&DE, kante_core::BBox::around(p, 500.));
    off.add_address("Hauptstraße", "4", "", "Düsseldorf", "", "DE-NW", ll(51.2201, 6.77));
    let ix = build_from_raw_with(&Timetable::default(), raw, &off, &mut |_| {});
    assert_eq!(ix.stats().houses, 1);
    assert_eq!(ix.search("Hauptstr. 4 40213", None, 1)[0].detail, "40213 Düsseldorf");
}

#[test]
fn ranges_and_staircases_are_one_house_number() {
    use kante_search::{build_from_raw_with, Official};
    let mut raw = RawData::default();
    let p = ll(48.22, 16.42);
    raw.add_addr("Dorfstraße", "19", "1220", "Wien", p);
    raw.add_addr("Dorfstraße", "19 - 21", "1220", "Wien", p);
    raw.add_addr("Dorfstraße", "19-21/7", "1220", "Wien", p);
    let off = Official::for_region(&AT, kante_core::BBox::around(p, 500.));
    let ix = build_from_raw_with(&Timetable::default(), raw, &off, &mut |_| {});
    assert_eq!(ix.search("Dorfstr. 19-21/7 1220", None, 1)[0].name, "Dorfstraße 19-21/7");
    assert_eq!(ix.search("Dorfstr. 19–21 1220", None, 1)[0].name, "Dorfstraße 19 - 21");
    assert_eq!(ix.search("Dorfstr. 19 1220", None, 1)[0].name, "Dorfstraße 19");
}

#[test]
fn a_swiss_street_survives_five_thousand_german_namesakes() {
    use kante_search::{build_from_raw_with, load, save_places, save_stations, Official, PLACES_FILE};
    let dir = std::path::Path::new(env!("CARGO_TARGET_TMPDIR")).join(format!("common-{}", std::process::id()));
    let ch = ll(47.37, 8.54);
    let de = ll(53.076, 8.807);
    save_places(&dir.join(PLACES_FILE), 2, |i| {
        let mut raw = RawData::default();
        let region = if i == 0 {
            raw.add_addr("Bahnhofstrasse", "3", "8001", "Zürich", ch);
            &CH
        } else {
            for j in 0..5000 {
                let p = ll(48. + (j / 100) as f64 * 0.02, 7. + (j % 100) as f64 * 0.02);
                raw.add_addr("Bahnhofstraße", "3", "12345", &format!("Dorf{j}"), p);
            }
            raw.add_addr("Bahnhofstraße", "3", "28195", "Bremen", de);
            &DE
        };
        let off = Official::for_region(region, kante_core::BBox::from_deg(45., 5., 56., 16.));
        Ok(build_from_raw_with(&Timetable::default(), raw, &off, &mut |_| {}))
    }).unwrap();
    let stations = dir.join("search.bin");
    save_stations(&stations, &Timetable::default()).unwrap();
    let ix = load(&stations).unwrap();
    for p in [ch, de] {
        for q in ["bahnhofstrasse", "bahnhofstr. 3"] {
            let hits = ix.search(q, Some(p), 3);
            assert!(hits.iter().any(|h| h.pos == p), "{q}: {hits:?}");
            let area = kante_core::BBox::around(p, 2000.);
            let hits = ix.search_within(q, Some(p), Some(area), 3);
            assert_eq!(hits[0].pos, p);
        }
    }
    drop(ix);
    std::fs::remove_file(stations).unwrap();
    std::fs::remove_file(dir.join(PLACES_FILE)).unwrap();
    std::fs::remove_dir(dir).unwrap();
}

#[test]
fn regional_station_names_work_without_maps() {
    let mut tt = tt_with_stations("joined", &[
        ("de:1:1", "Köln Hbf", 50.94, 6.96, 100, true),
        ("de:1:2", "Köln ZOB", 50.95, 6.96, 50, false),
        ("de:1:3", "Rostock Pbf", 54.08, 12.13, 50, true),
        ("at:49:1", "Wien Hauptbahnhof", 48.185, 16.376, 1000, true),
        ("at:49:2", "Praterbrücke", 48.203, 16.435, 100, false),
        ("at:49:3", "Deißenhofergasse", 48.158, 16.279, 100, false),
    ]);
    tt.feeds.push(kante_core::Feed { countries: vec!["at".into(), "de".into()], ..Default::default() });
    let ix = kante_search::build(&tt, &[], None).unwrap();
    for (q, i) in [("Cologne Hauptbahnhof", 0), ("Koeln Busbahnhof", 1), ("Personenbahnhof Rostock", 2),
        ("Vienna Hbf", 3), ("Prtaerbrücke", 4), ("Deßienhofergasse", 5)] {
        assert_eq!(ix.search(q, None, 1)[0].station, Some(i), "{q}");
    }
    assert_eq!(ix.search("Hauptbahnhof", Some(ll(50.94, 6.96)), 1)[0].station, Some(0));
    assert_eq!(ix.search("Hauptbahnhof", None, 1)[0].station, Some(3));
}

#[test]
fn short_street_without_postcode_keeps_map_number_and_loses_administrative_title() {
    use kante_search::{build_from_raw_with, Official};
    let mut off = Official::for_region(&DE, kante_core::BBox::from_deg(47., 5., 56., 16.));
    let pos = ll(54.08, 12.13);
    off.add_address("Gartenstr.", "5A", "", "Rostock, Hansestadt", "Rostock, Hansestadt", "DE-MV", pos);
    let mut raw = RawData::default();
    raw.add_addr("Gartenstraße", "5a", "18055", "Rostock", ll(54.0801, 12.13));
    let ix = build_from_raw_with(&Timetable::default(), raw, &off, &mut |_| {});
    let hit = &ix.search("Gartenstr. 5A 18055", None, 1)[0];
    assert_eq!(ix.stats().houses, 1);
    assert_eq!(hit.pos, pos);
    assert_eq!(hit.detail, "18055 Rostock");
    assert!(hit.name.ends_with(" 5a"));
}

#[test]
fn station_abbreviations_do_not_depend_on_the_loaded_feeds() {
    let ix = world();
    assert_eq!(first(&ix, "Bern Bf").name, "Bern, Bahnhof");
    let tt = tt_with_stations("", &[
        ("ch:1", "Zürich HB", 47.37, 8.54, 16_000, true),
        ("ch:2", "Stuttgart Hbf", 48.78, 9.18, 100, true),
    ]);
    let ix = build_from_raw(&tt, &RawData::default());
    assert_eq!(first(&ix, "Stuttgart Hauptbahnhof").station, Some(1));
}

#[test]
fn platform_numbers_find_the_same_station_in_single_and_joined_indexes() {
    use kante_core::Feed;
    use kante_search::{load, save_places, save_stations, PLACES_FILE};
    let dir = std::path::Path::new(env!("CARGO_TARGET_TMPDIR")).join(format!("platform-{}", std::process::id()));
    let path = dir.join("search.bin");
    let places = || {
        let mut raw = RawData::default();
        raw.add_addr("Wankdorfstrasse", "1", "3014", "Bern", ll(46.965, 7.46));
        raw
    };
    save_places(&dir.join(PLACES_FILE), 1, |_| Ok(build_from_raw(&Timetable::default(), &places()))).unwrap();
    let rows = [
        ("ch:1", "Bern Wankdorf", 46.9678, 7.4655, 3400, true),
        ("de:2", "Berlin Hbf", 52.52, 13.37, 300, true),
    ];
    let check = |ix: &SearchIndex| {
        for q in ["Bern Wankdorf, Gleis 1", "Bern Wankdorf Gl. 1", "Bern Wankdorf train station platform 1"] {
            let hits = ix.search(q, None, 10);
            assert_eq!(hits.iter().map(|h| h.station).collect::<Vec<_>>(), [Some(0)], "{q}");
        }
        assert_eq!(first(ix, "Wankdorfstrasse 1 Bern").kind, HitKind::Address);
    };
    for n in 1..=2 {
        let mut tt = tt_with_stations("", &rows[..n]);
        tt.feeds = ["ch", "delfi"][..n].iter().map(|id| Feed { id: (*id).into(), ..Default::default() }).collect();
        tt.station_feed = vec![0, 1][..n].to_vec().into();
        save_stations(&path, &tt).unwrap();
        check(&load(&path).unwrap());
        check(&build_from_raw(&tt, &places()));
    }
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn joined_stations_keep_the_owner_and_match_the_other_name_and_town() {
    use kante_core::{Feed, StationName, NAME_OTHER_FEED};
    use kante_search::{save_places, save_stations, load, PLACES_FILE};
    let mut tt = tt_with_stations("", &[
        ("ch:1", "Bern", 46.95, 7.4, 1000, true),
        ("de:2", "Hauptbahnhof", 48.784, 9.18, 300, true),
        ("de:3", "S+U Berlin Hauptbahnhof", 52.52, 13.37, 100, true),
        ("de:4", "Berlin Hbf Nord", 52.52, 13.37, 120, true),
    ]);
    tt.feeds = vec![
        Feed { id: "ch".into(), countries: vec!["ch".into()], ..Default::default() },
        Feed { id: "delfi".into(), countries: vec!["de".into()], ..Default::default() },
    ];
    tt.station_feed = vec![0,1,1,1].into();
    tt.station_towns = ["", "Stuttgart", "Berlin", "Berlin"].into_iter().collect();
    tt.strings.push("Berlin Hbf");
    tt.strings.push("Lehrter Bahnhof");
    for name in 0..2 {
        tt.station_names.push(StationName { name, station: 2, kind: NAME_OTHER_FEED, feed: 0, pad: [0; 2] });
    }
    let dir = std::path::Path::new(env!("CARGO_TARGET_TMPDIR")).join(format!("feed-names-{}", std::process::id()));
    let path = dir.join("search.bin");
    save_places(&dir.join(PLACES_FILE), 1, |_| Ok(SearchIndex::default())).unwrap();
    save_stations(&path, &tt).unwrap();
    let ix = load(&path).unwrap();
    for q in ["Stuttgart Hbf", "Hbf Stuttgart", "Hauptbahnhof Stuttgart"] {
        assert_eq!(first(&ix, q).station, Some(1), "{q}");
    }
    for q in ["Berlin Hbf", "Lehrter Bahnhof"] {
        let h = first(&ix, q);
        assert_eq!(h.name, "S+U Berlin Hauptbahnhof", "{q}");
        assert_eq!(ix.resolve(&h.id).unwrap().station, Some(2));
    }
    assert_eq!(ix.search("Hauptbahnhof", Some(ll(48.78,9.18)), 1)[0].station, Some(1));
    assert_eq!(first(&ix, "Bern").station, Some(0));
    assert_eq!(first(&ix, "Bern Gleis 2").station, Some(0));
    assert_eq!(first(&ix, "Bern train station platform 2").station, Some(0));
    assert_eq!(first(&ix, "Berlin Hbf 1").station, Some(2));
    drop(ix);
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn an_address_uses_the_town_even_when_the_street_also_names_a_town() {
    use kante_search::{build_from_raw_with, load, save_places, save_stations, Official, PLACES_FILE};
    let dir = std::path::Path::new(env!("CARGO_TARGET_TMPDIR")).join(format!("named-town-{}", std::process::id()));
    let station_file = dir.join("search.bin");
    // Multiple regions have a town called Berg and the street Am Berg.
    // The nearest one has a town beginning with the requested name.
    let near = ll(47.4, 8.5);
    save_places(&dir.join(PLACES_FILE), 6, |i| {
        let p = ll(47.4 + i as f64 * 0.3, 8.5);
        let (region, pc) = if i == 0 { (&CH, "8001") } else { (&DE, "77777") };
        let mut raw = RawData::default();
        raw.add_addr("Am Berg", "7", pc, if i == 5 { "Sonnenau" } else { "Sonnenauwald" }, p);
        raw.add_addr("Andere Straße", "3", pc, "Berg", ll(p.lat_deg() + 0.001, 8.5));
        raw.add_addr("Andere Straße", "4", pc, "Sonnenau", ll(p.lat_deg() + 0.002, 8.5));
        let off = Official::for_region(region, kante_core::BBox::around(p, 1000.));
        Ok(build_from_raw_with(&Timetable::default(), raw, &off, &mut |_| {}))
    }).unwrap();
    save_stations(&station_file, &Timetable::default()).unwrap();
    let ix = load(&station_file).unwrap();
    for q in ["Am Berg 7 Sonnenau", "Sonnenau Am Berg 7"] {
        for at in [None, Some(near)] {
            let hit = &ix.search(q, at, 3)[0];
            assert_eq!(hit.detail, "77777 Sonnenau", "{q} {at:?}");
        }
    }
    drop(ix);
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn unrelated_foreign_departures_do_not_rescale_swiss_stations() {
    use kante_core::Feed;
    use kante_search::{load, save_places, save_stations, PLACES_FILE};
    let dir = std::path::Path::new(env!("CARGO_TARGET_TMPDIR")).join(format!("weights-{}", std::process::id()));
    save_places(&dir.join(PLACES_FILE), 1, |_| Ok(SearchIndex::default())).unwrap();
    let st = dir.join("search.bin");
    let rows = [
        ("ch:1", "Ortsplatz West", 47.2, 8.5, 100, true),
        ("ch:2", "Ortsplatz Nord", 47.3, 8.5, 100, true),
        ("ch:3", "Knoten", 47.4, 8.5, 1000, true),
        ("de:4", "Hafen", 53.5, 10.0, 50000, true),
    ];
    let ranked = |tt: &Timetable| {
        save_stations(&st, tt).unwrap();
        load(&st).unwrap().search("Ortsplatz", None, 2).into_iter()
            .map(|h| (h.station, h.score)).collect::<Vec<_>>()
    };
    let before = ranked(&tt_with_stations("", &rows[..3]));
    assert_eq!(before.len(), 2);
    assert_eq!(before[0].0, Some(0));
    assert_eq!(before[1], (Some(1), before[0].1));
    let mut rows = rows;
    // Joining also adds departures at a Swiss hub.
    rows[2].4 += 500;
    let mut joined = tt_with_stations("", &rows);
    joined.feeds = vec![Feed { id: "ch".into(), ..Default::default() }, Feed { id: "de".into(), ..Default::default() }];
    joined.station_feed = vec![0, 0, 0, 1].into();
    assert_eq!(ranked(&joined), before);
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn both_sides_of_a_border_find_the_rail_hub_regardless_of_feed_order() {
    use kante_core::{BBox, Feed};
    use kante_search::{build_from_raw_with, load, save_places, save_stations, Official, PLACES_FILE};
    let dir = std::path::Path::new(env!("CARGO_TARGET_TMPDIR")).join(format!("border-{}", std::process::id()));
    let path = dir.join("search.bin");
    let a = ll(47.659, 9.177);
    let b = ll(47.652, 9.169);
    let mut tied = None;
    for swap in [false, true] {
        save_places(&dir.join(PLACES_FILE), 2, |i| {
            let mut raw = RawData::default();
            let (region, pos, pc) = if (i == 0) ^ swap {
                (&CH, b, "8000")
            } else {
                (&DE, a, "78462")
            };
            raw.add_addr("Marktgasse", "1", pc, "Grenzdorf", pos);
            if region.id == DE.id {
                raw.add_addr("Kirchplatz", "5", "78462", "Seeburg", pos);
            }
            let off = Official::for_region(region, BBox::around(a, 5000.));
            Ok(build_from_raw_with(&Timetable::default(), raw, &off, &mut |_| {}))
        }).unwrap();
        let mut tt = tt_with_stations("", &[
            ("ch:1", "Grenzdorf, Bahnhof", b.lat_deg(), b.lon_deg(), 1500, false),
            ("de:2", "Grenzdorf Bahnhof", a.lat_deg(), a.lon_deg(), 500, true),
            ("de:3", "Seeburg Bahnhof", a.lat_deg(), a.lon_deg(), 500, true),
            ("ch:4", "Main train station", b.lat_deg(), b.lon_deg(), 8000, false),
            ("ch:5", "Seestadt", b.lat_deg(), b.lon_deg(), 250, true),
            ("de:6", "Seestern", a.lat_deg(), a.lon_deg(), 3500, true),
        ]);
        tt.feeds = vec![
            Feed { id: "ch".into(), countries: vec!["ch".into()], ..Default::default() },
            Feed { id: "delfi".into(), countries: vec!["de".into()], ..Default::default() },
        ];
        if swap { tt.feeds.reverse(); }
        let (ch, de) = (swap as u8, !swap as u8);
        tt.station_feed = vec![ch, de, de, ch, ch, de].into();
        save_stations(&path, &tt).unwrap();
        let ix = load(&path).unwrap();
        for centre in [Some(a), Some(b), None] {
            assert_eq!(ix.search("Grenzdorf", centre, 6)[0].id, "st:de:2");
        }
        // A highly popular generic name cannot win by dropping the town.
        assert_eq!(ix.search("Seeburg main train station", Some(b), 1)[0].id, "st:de:3");
        assert_eq!(ix.search("Seest", None, 1)[0].id, "st:de:6");
        let order = ix.search("Marktgasse 1", None, 2).iter().map(|h| h.pos).collect::<Vec<_>>();
        assert_eq!(order.len(), 2);
        assert_eq!(tied.get_or_insert(order.clone()), &order);
        for (pos, pc) in [(a, "78462"), (b, "8000")] {
            let hits = ix.search("Marktgasse 1 Grenzdorf", Some(pos), 2);
            assert!(hits[0].detail.contains(pc));
            assert_eq!(ix.search_within("Marktgasse 1", None, Some(BBox::around(pos, 200.)), 1)[0].pos, pos);
        }
        assert_eq!(ix.search("Marktgasse 1 78462", Some(b), 1)[0].pos, a);
        assert_eq!(ix.search("Marktgasse 1 Grenzdorf Schweiz", Some(a), 1)[0].pos, b);
        assert_eq!(ix.search("Marktgasse 1 Grenzdorf Deutschland", Some(b), 1)[0].pos, a);
    }
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn a_town_stop_only_lifts_its_own_rail_hub() {
    let tt = tt_with_stations("", &[
        ("de:1", "Neustadt, Ort", 50.463, 12.334, 800, false),
        ("de:2", "Neustadt Hauptbahnhof", 49.350, 8.141, 1200, true),
    ]);
    let ix = kante_search::build(&tt, &[], None).unwrap();
    assert_eq!(ix.search("Neustadt", Some(ll(50.463, 12.334)), 1)[0].id, "st:de:1");
    assert_eq!(ix.search("Neustadt", Some(ll(49.350, 8.141)), 1)[0].id, "st:de:2");
}

#[test]
fn an_unlocated_category_prefers_the_service_to_a_namesake() {
    let mut raw = RawData::default();
    raw.add_poi("Post Office", "", "Museum", 41, CLASS_POI, "", "Ort", ll(47., 8.), 4);
    raw.add_poi("Post Office", "", "Post office", 36, CLASS_POI, "", "Dorf", ll(48., 9.), 8);
    let ix = kante_search::build_from_raw(&Timetable::default(), &raw);
    for q in ["post office", "post ofice"] {
        assert_eq!(ix.search(q, None, 1)[0].id, "poi:8");
    }
}
