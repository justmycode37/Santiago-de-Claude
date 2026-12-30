use serde_json::{json, Value};

fn ask(q: Value) -> Value {
    let answer: Value = serde_json::from_str(&crate::answer(&json!({"incoming":q}).to_string())).unwrap();
    assert!(answer.get("wrong").is_none(), "{q} => {answer}");
    answer["is"].clone()
}

fn place(s: &str) -> Value {
    ask(json!({"place":{"text":s}}))
}

#[test]
fn swiss_addresses() {
    for (text, q, name) in [
        ("Kunsthaus Zürich, Heimplatz 1, 8001 Zürich", "Heimplatz 1, 8001 Zürich", "Kunsthaus Zürich"),
        ("Café Bar 1900\nRue du Rhône 42 bis, 1204 Genève", "Rue du Rhône 42 bis, 1204 Genève", "Café Bar 1900"),
        ("Salle\n6, Place du Petit-Saconnex\n1209 Genève", "Place du Petit-Saconnex 6, 1209 Genève", "Salle"),
    ] {
        assert_eq!(place(text), json!({"q":q, "name":name}), "{text}");
    }
    for (text, q) in [
        ("22 Via Nassa\n6900 Lugano, Svizzera", "Via Nassa 22, 6900 Lugano"),
        ("Seestrasse 12–14, CH-8002 Zürich, Stock 3, Schweiz", "Seestrasse 12–14, CH-8002 Zürich"),
        ("Meet @14.30, 1204 Genève", "Meet @14.30, 1204 Genève"),
        ("Treffpunkt @19.30, 15. Mai, Kramgasse 12, 3011 Bern", "Kramgasse 12, 3011 Bern"),
    ] {
        assert_eq!(place(text), json!({"q":q}), "{text}");
    }
}

#[test]
fn map_priority_and_geo() {
    for (text, expected) in [
        ("geo:47,8?q=47.37,8.54(Kunsthaus+Z%C3%BCrich)", json!({"at":[8.54,47.37],"name":"Kunsthaus Zürich"})),
        ("geo:0,0?z=17&q=Kramgasse+49,+Bern", json!({"q":"Kramgasse 49, Bern"})),
        ("Location: geo:47.37,8.54?z=17", json!({"at":[8.54,47.37]})),
        (
            "https://www.google.com/maps/place/Here/@47.1,8.1,17z/data=!3d47.37!4d8.54!16",
            json!({"at":[8.54,47.37],"name":"Here"}),
        ),
        ("https://maps.google.ch/?q=loc:47.37+8.54", json!({"at":[8.54,47.37]})),
        ("https://maps.apple.com/?coordinate=47.37%2C8.54&name=A%2BB", json!({"at":[8.54,47.37],"name":"A+B"})),
        ("https://www.openstreetmap.org/?mlat=47.37&mlon=8.54#map=17/46.2/6.1", json!({"at":[8.54,47.37]})),
        ("https://www.google.com/maps/search/Kunsthaus+Z%C3%BCrich/@46.1,7.2,13z", json!({"q":"Kunsthaus Zürich"})),
        ("https://a.ch/?q=12.50,13.20+CHF", json!({"q":"12.50,13.20 CHF"})),
        ("Meet here: 47.370, 8.540", json!({"at":[8.54,47.37],"name":"Meet here: 47.370, 8.540"})),
    ] {
        assert_eq!(place(text), expected, "{text}");
    }
    let at = &place("47°22′36.8″S, 8°32′30.1″W")["at"];
    assert!((at[0].as_f64().unwrap() + 8.541694).abs() < 0.000001);
    assert!((at[1].as_f64().unwrap() + 47.376889).abs() < 0.000001);
}

#[test]
fn bounded_and_untrusted_fields() {
    for text in [
        "geo:0,0",
        "geo:99,8",
        "Location: content://a?address=Bern",
        "javascript:open('https://maps.app.goo.gl/foo')",
        "geo:0,0?q=intent%3A%2F%2Fa",
        "https://m.ch/?q=https%3A%2F%2Fa",
    ] {
        assert!(place(text).is_null(), "{text}");
    }
    assert_eq!(place(&"a".repeat(100_000))["q"], "a".repeat(120));
    assert!(place(&format!("{}Bern", " ".repeat(4000))).is_null());
    assert_eq!(ask(json!({"decode":"B%C3%A4r+%FF,+Z%C3%BCrich"})), "Bär %FF, Zürich");
    assert_eq!(ask(json!({"withoutShare":"?debug&a=%20"})), "?debug&a=%20");
    assert_eq!(ask(json!({"withoutShare":"?a=one%20two&text=b&a=3"})), "?a=one+two&a=3");
    assert_eq!(
        ask(json!({"fields":{"hash":"#go=share&text=Bern&text=Ost","search":"?text=Basel"}})),
        json!({"title":null,"text":"Bern","url":null})
    );
}

#[test]
fn intent_and_host_validation() {
    let read = |url: &str| {
        ask(
            json!({"link":{"site":"https://app.test/app/", "server":"https://preview.test:10000", "custom":true, "url":url}}),
        )
    };
    for url in [
        "http://app.test/app/#go=home",
        "https://app.test.evil/app/#go=home",
        "https://app.test:444/app/#go=home",
        "https://user@app.test/app/#go=home",
        "https://app.test/apps/#go=home",
        "file:///a#go=home",
        "https://example.org/j/ABC123",
    ] {
        assert!(read(url).is_null(), "{url}");
    }
    assert_eq!(read("https://app.test:443/app/index.html#go=board&id=8507000"), json!({"kind":"board","id":"8507000"}));
    assert_eq!(read("https://preview.test:10000/j/ABC123?lang=de#ZXY987"), json!({"kind":"journey","id":"ZXY987"}));
    assert_eq!(read("santiago://open#go=search&q=Z%C3%BCrich+%2B"), json!({"kind":"search","id":"Zürich +"}));
    assert_eq!(read("santiago://open#event/caf%C3%A9%2F1"), json!({"kind":"event","id":"café/1"}));
    for hash in [
        "go=board&id=850700",
        "go=recent&id=A-B",
        "go=home&x=1",
        "event/%FF",
        "skiday/area/2027-02-29",
        "go=journey&id=",
    ] {
        assert!(read(&format!("santiago://open#{hash}")).is_null(), "{hash}");
    }
    for hash in ["skiday/a%2Fb", "hike/s%3A1%00", "event/..%2Fski", "hike/host:7"] {
        assert!(ask(json!({"hash":{"hash":hash,"asset":true}})).is_null(), "{hash}");
    }
}

#[test]
fn embedded_share_is_read_once_and_journeys_win() {
    let resolve = |text: &str| {
        ask(json!({"resolve":{"fields":{"text":text},"site":"https://app.test/app/","server":"https://preview.test"}}))
    };
    assert!(resolve("geo:47.37,8.54\nhttps://app.test/app/#r=ab").is_null());
    assert!(resolve("https://app.test/app/#go=share&text=Bern https://preview.test/j/abc123.").is_null());
    assert_eq!(
        resolve("Meet here! https://app.test/app/#go=share&text=geo%3A47.37%2C8.54."),
        json!({"place":{"at":[8.54,47.37]},"expand":null,"inside":true})
    );
    assert_eq!(
        resolve("https://app.test/app/#go=share&text=https%3A%2F%2Fmaps.app.goo.gl%2FX"),
        json!({"place":null,"expand":null,"inside":true})
    );
}

#[test]
fn only_a_standalone_maps_shortener_can_be_expanded() {
    let expand = |text: &str| {
        ask(json!({"resolve":{"fields":{"text":text},"site":"https://app.test/app/", "server":"https://preview.test"}}))
            ["expand"]
            .clone()
    };
    assert_eq!(expand("Private label\nhttps://maps.app.goo.gl/a-b?x=1)."), "https://maps.app.goo.gl/a-b?x=1");
    assert_eq!(expand("Bern:https://goo.gl/maps/X!"), "https://goo.gl/maps/X");
    for text in [
        "https://maps.app.goo.gl.evil/f",
        "http://maps.app.goo.gl/f",
        "https://goo.gl/maps/%2Ffoo",
        "https://maps.app.goo.gl/user/lookup",
        "https://x@maps.app.goo.gl/f",
        "https://evil.test/?url=https://maps.app.goo.gl/f",
        "geo:47.37,8.54\nhttps://maps.app.goo.gl/X",
        "javascript:open('https://maps.app.goo.gl/X')",
        "https://app.test/app/#go=share&text=Bern https://maps.app.goo.gl/f",
    ] {
        assert!(expand(text).is_null(), "{text}");
    }
}

#[test]
fn widget_position_and_pin_coverage() {
    let needs = |hash: &str| ask(json!({"position":{"hash":hash,"home":true,"work":false}}));
    for hash in ["#go=home", "#go=departures", "#go=recent&id=x", "#go=saved&id=abc"] {
        assert_eq!(needs(hash), true);
    }
    for hash in ["#go=work", "#go=board&id=8507000", "#go=journey&id=ABC-123", "#go=search"] {
        assert_eq!(needs(hash), false);
    }
    let resolved = |expanded: &str| {
        ask(json!({"resolve":{
            "fields":{"text":"Museum\nhttps://maps.app.goo.gl/X"}, "site":"https://app.test/app/", "server":"https://preview.test", "expanded":expanded
        }}))
    };
    let pin = resolved("https://maps.google.com/?q=46.948,7.4474");
    assert_eq!(pin["place"], json!({"at":[7.4474,46.948],"name":"Museum"}));
    assert_eq!(pin["inside"], true);
    assert_eq!(resolved("https://maps.google.com/?q=48.85,2.35")["inside"], false);
    assert_eq!(resolved("https://maps.google.com/")["place"], json!({"q":"Museum"}));
}
