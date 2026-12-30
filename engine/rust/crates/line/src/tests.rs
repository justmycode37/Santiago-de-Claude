use super::*;
fn ask(value: Value) -> Value {
    serde_json::from_value::<Question>(value).unwrap().answer()
}
#[test]
fn names() {
    for (mode, category, name, label) in [
        (1, "ic", " IC61 ", "IC 61"),
        (1, "s", "S001", "S1"),
        (3, "B", "000063", "63"),
        (1, "B", "08", "R 8"),
        (8, "CC", "12", "R 12"),
        (4, "B", "M80", "M80"),
        (1, "IC", "–", "IC"),
        (0, "IR", "IR", "IR"),
        (9, "T", "1", "FUN 1"),
    ] {
        assert_eq!(ask(json!({"show":{ "category":category, "name":name,"mode":mode}}))["label"], label);
    }
    let line = ask(json!({"show":{"name":"IC","mode":1,"category":"IC","board":"1345"}}));
    assert_eq!(line["label"], "IC 1345");
    assert_eq!(ask(json!({"show":{"name":"B20","mode":3,"category":"B","board":"42"}}))["label"], "B20");
    assert_eq!(ask(json!({"show":{"name":"01","mode":8,"category":"CC","operator":"Rigi"}}))["key"], "8|cc|01|Rigi");
    assert_eq!(reference(" s 7"), "S7");
    assert_eq!(unpad("000X"), "0X");
}
#[test]
fn liveries() {
    let color = |op: &str, c: &str, n: &str, to: &str| {
        ask(json!({"paint":{"operator":op,"category":c,"number":n,"to":to}}))["bg"].as_u64().unwrap()
    };
    assert_eq!(color(" Städtische Verkehrsbetriebe BERN ", "T", "009", ""), 0xfdc300);
    assert_eq!(color("Verkehrsbetriebe Zürich", "T", "6", ""), 0xd89d3e);
    assert_eq!(color("SBB", "IC", "1", ""), 0xeb0000);
    let paint = |to: &str| {
        ask(
            json!({"paint":{"operator":"Sample","category":"S","name":"S3","to":to,"table":{"sample":{"S3":"111111@A;B|222222@C","3":"333333","*":"444444"}}}}),
        )
    };
    assert_eq!(paint("C")["bg"], 0x222222);
    assert_eq!(paint("D | B")["bg"], 0x111111);
    assert_eq!(paint("D")["bg"], 0x444444);
    for c in [0x123456, 0xabcdef, 0xffffff, 0x000000, 0x838383] {
        let p = colors(c, None);
        assert!(contrast(p.fg, c) >= 4.5);
        assert!(contrast(p.line, 0xffffff) >= 1.25);
        assert!(contrast(p.dark_line, 0x16191e) >= 2.);
    }
}

#[test]
fn map_edges_and_rims() {
    let route = |color: u32, subtle: bool| ask(json!({"route": {"color": color, "subtle": subtle}}));
    assert_eq!(route(0xffffff, true), json!({"light": 0xb8b8b8, "dark": null}));
    assert_eq!(route(0, true), json!({"light": null, "dark": 0x737373}));
    assert_eq!(route(0xffffff, false), json!({"light": 0x151c26, "dark": 0x10151e}));
    let rim = |extra: bool, dark: bool| ask(json!({"rim":{"bg":0xffffff,"fg":0x14161a,"extra":extra,"dark":dark}}));
    assert_eq!(rim(true, false), 0xffd34b);
    assert_eq!(rim(false, false), 0x14161a);
    assert_eq!(rim(false, true), 0x0b0d10);
    assert_eq!(ask(json!({"strongEdge":{"bg":0xffffff,"fg":0x14161a,"color":0x14161a,"dark":true}})), Value::Null);
}
