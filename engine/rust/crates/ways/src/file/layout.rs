//! Expand only the requested station in a compact rail layout pack.
use super::*;

pub fn layout(mut pack: Value, uic: &str) -> Result<Value> {
    if uic.len() != 7 || !uic.bytes().all(|b| b.is_ascii_digit()) {
        return Err("invalid layout id");
    }
    let s = pack.get_mut("stations").and_then(|v| v.get_mut(uic)).ok_or("missing layout")?.take();
    let key = format!("rail-{uic}");
    let strings = |k: &str| Vec::<String>::deserialize(&s[k]).map_err(|_| "invalid layout metadata");
    let evidence = strings("evidence")?;
    let has = |tag: &str| evidence.iter().any(|e| e == tag);
    let sources = if s["outlineSources"].is_null() { vec![] } else { strings("outlineSources")? };
    let mut notes =
        vec![["outline", "kerb", "axis", "length", "paving"].into_iter().find(|e| has(e)).unwrap_or("none")];
    if sources.iter().any(|s| s.contains("swissTLM3D")) {
        notes.push("swissTLM3D");
    }
    notes.push("heights");
    if has("construction") {
        notes.push("construction");
    }
    let mut attribution =
        vec!["© OpenStreetMap contributors (ODbL)".to_string(), "ATLAS · opentransportdata.swiss".into()];
    if has("paving") {
        attribution.push("SWISSIMAGE · © swisstopo".into())
    }
    if has("survey") {
        attribution.push("SBB Open Data · BehiG platform edges".into())
    }
    attribution.extend(sources);
    let list = |k: &str| s[k].as_array().ok_or("invalid layout table");
    let z = |v: &Value| bound(v, 100.).map(|n| n * 4.5);
    let mut levels = vec![];
    for l in list("levels")? {
        levels.push(json!({"id":l,"z":z(l)?}));
    }
    let mut drawing = json!({"key":key,"name":s["name"],"built":pack["built"],"origin":s["origin"],"attribution":attribution,"levels":levels});
    let mut plan = drawing.clone();
    plan["bbox"] = s["bbox"].clone();
    plan["uics"] = json!([uic]);
    plan["layout"] = json!(notes);
    plan["graph"] = json!({"nodes":[],"edges":[]});
    for r in list("slabs")? {
        rows(&mut drawing, "slabs")?.push(json!({"level":r[0],"z":z(&r[0])?,"rings":r[1]}));
    }
    for r in list("walls")? {
        rows(&mut drawing, "walls")?.push(json!({"level":r[0],"z":z(&r[0])?,"line":r[1],"kind":r[2]}));
    }
    for r in list("tracks")? {
        let mut track = json!({"z":z(&r[0])?-if r[2]=="tram"{0.}else{1.1},"line":r[1]});
        if matches!(r[2].as_str(), Some("tram" | "light_rail" | "narrow_gauge")) {
            track["kind"] = r[2].clone();
        }
        rows(&mut drawing, "tracks")?.push(track);
    }
    for r in list("labels")? {
        let kind = r[4].as_str().filter(|s| !s.is_empty()).unwrap_or("platform");
        rows(&mut drawing, "labels")?.push(json!({"z":z(&r[0])?,"x":r[1],"y":r[2],"text":r[3],"kind":kind}));
    }
    for r in list("rooms")? {
        let rings = r[1].as_array().filter(|a| !a.is_empty()).ok_or("missing layout room")?;
        let (l, h) = (z(&r[0])?, bound(&r[4], 1000.)?);
        let mut body = json!({"ring":rings[0],"name":r[2],"kind":r[3]});
        if r[3] == "room" {
            body["level"] = r[0].clone();
            body["height"] = h.into();
            body["z"] = l.into();
            rows(&mut drawing, "rooms")?.push(body);
        } else {
            body["holes"] = json!(rings[1..]);
            body["top"] = (l + h).into();
            body["base"] = if r[3] == "roof" { l + h - 0.35 } else { l }.into();
            rows(&mut drawing, "shell")?.push(body);
        }
    }
    for r in list("lifts")? {
        xy(&r[0])?;
        let zs = r[1].as_array().ok_or("invalid lift")?.iter().map(z).collect::<Result<Vec<_>>>()?;
        rows(&mut drawing, "connectors")?.push(json!({"kind":"elevator","xy":r[0],"zs":zs}));
    }
    for r in list("stairs")? {
        let (a, b) = (bound(&r[0], 100.)?, bound(&r[1], 100.)?);
        let line = r[2].as_array().ok_or("invalid stairs")?.iter().map(xy).collect::<Result<Vec<_>>>()?;
        let mut at = vec![0.];
        for p in line.windows(2) {
            at.push(at.last().unwrap() + (p[0][0] - p[1][0]).hypot(p[0][1] - p[1][1]));
        }
        let length = *at.last().unwrap();
        if length == 0. {
            continue;
        }
        let pts: Vec<_> = line.iter().zip(at).map(|(&[x, y], d)| [x, y, 4.5 * (a + (b - a) * d / length)]).collect();
        let mut c = json!({"kind":r[3],"levels":[a.min(b),a.max(b)],"pts":pts,"width":2});
        if r[3] == "stairs" {
            c["steps"] = json!(((4.5 * (a - b).abs() / 0.17).round() as u32).max(2));
        }
        rows(&mut drawing, "connectors")?.push(c);
    }
    let stops = derived::place(uic, &mut plan, &mut drawing);
    let mut plan = model(plan, &key)?;
    if let Some(stops) = stops {
        plan["stops"] = stops;
    }
    Ok(json!({"model":plan,"solid":solid(drawing,&key)?}))
}
