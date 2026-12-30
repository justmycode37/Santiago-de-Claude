//! Reader for the published station files. Preserve survey fields used only
//! by renderers, but give every consumer the same defaults and checked indices.
use serde::Deserialize;
use serde_json::{json, Value};
mod layout;
pub use layout::layout;

type Result<T> = std::result::Result<T, &'static str>;

/// Accept the generated assignment (including its leading comments), or
/// already unpacked JSON. Never evaluate a script or scan inside JSON strings.
pub fn payload(text: &str) -> Result<Value> {
    if text.len() > 16 << 20 {
        return Err("oversized station file");
    }
    let mut s = text.trim_start();
    while s.starts_with("//") {
        s = s.split_once('\n').ok_or("missing station assignment")?.1.trim_start();
    }
    if !s.starts_with(['{', '[']) {
        if s.starts_with('<') {
            return Err("unexpected station document");
        }
        s = s
            .match_indices('=')
            .find_map(|(i, _)| {
                let value = s[i + 1..].trim_start();
                (!s[..i].ends_with(['=', '!']) && value.starts_with(['{', '['])).then_some(value)
            })
            .ok_or("missing station assignment")?;
    }
    serde_json::from_str(s.trim_end().trim_end_matches(';')).map_err(|_| "invalid station JSON")
}

/// The numbers on the signs (and in the timetable) can differ from
/// the distinct floors of the survey. Never merge two floors with one number.
pub fn numbering() -> Value {
    json!({
        "zurich":{"-5":-4,"-4":-3,"-3":-2},
        "burgdorf":{"-2":-1},
        "interlaken-west":{"-2":-1},
        "langenthal":{"-3":-1,"-2":-1},
        "lugano":{"-4":-3,"-3":-2,"-2":-1}
    })
}

fn rows<'a>(v: &'a mut Value, k: &str) -> Result<&'a mut Vec<Value>> {
    let a = v.as_object_mut().ok_or("invalid station object")?.entry(k).or_insert_with(|| json!([]));
    a.as_array_mut().ok_or("invalid station list")
}
fn defaults(v: &mut Value, fields: Value) -> Result<()> {
    let obj = v.as_object_mut().ok_or("invalid station row")?;
    for (k, d) in fields.as_object().unwrap() {
        let e = obj.entry(k).or_insert_with(|| d.clone());
        if e.is_null() {
            *e = d.clone();
        }
        if !(d.is_number() && e.is_number() || std::mem::discriminant(e) == std::mem::discriminant(d)) {
            return Err("invalid station field");
        }
    }
    Ok(())
}
fn string(v: &mut Value) -> Result<()> {
    if let Some(n) = v.as_f64() {
        *v = Value::String(n.to_string());
    }
    if v.is_string() {
        Ok(())
    } else {
        Err("invalid station label")
    }
}
fn label(v: &mut Value, k: &str) -> Result<()> {
    if !v.is_object() {
        return Err("invalid station row");
    }
    if v[k].is_null() {
        v[k] = json!("");
    }
    string(&mut v[k])
}
fn bound(v: &Value, limit: f64) -> Result<f64> {
    v.as_f64().filter(|x| x.abs() <= limit).ok_or("station number out of bounds")
}
fn level(v: &mut Value) -> Result<f64> {
    let l = bound(v, 100.)?;
    if l == 0. {
        *v = json!(0);
    }
    Ok(l)
}
fn xy(v: &Value) -> Result<[f64; 2]> {
    let p = <[f64; 2]>::deserialize(v).map_err(|_| "invalid station point")?;
    if p.iter().any(|n| n.abs() > 5000.) {
        return Err("distant station point");
    }
    Ok(p)
}
fn xyz(v: &mut Value, height: bool) -> Result<[f64; 2]> {
    let p = v.as_array_mut().ok_or("invalid station vertex")?;
    if !height && p.len() == 2 {
        p.push(json!(0));
    }
    if p.len() != 3 {
        return Err("invalid station vertex");
    }
    if height {
        bound(&p[2], 1000.)?;
    } else {
        level(&mut p[2])?;
    }
    Ok([bound(&p[0], 5000.)?, bound(&p[1], 5000.)?])
}

// Both the indoor filter and floor renderer index each segment in every
// 6 m cell touched by its box. A small file can otherwise exhaust the device.
#[derive(Default)]
struct Grid(f64);
impl Grid {
    fn edge(&mut self, a: [f64; 2], b: [f64; 2]) -> Result<()> {
        self.0 += ((b[0] - a[0]).abs() / 6. + 1.) * ((b[1] - a[1]).abs() / 6. + 1.);
        if self.0 > 1_000_000. {
            return Err("oversized station grid");
        }
        Ok(())
    }
    fn line(&mut self, v: &mut Value, closed: bool, third: Option<bool>) -> Result<()> {
        let mut first = None;
        let mut prev = None;
        for p in v.as_array_mut().ok_or("invalid station line")? {
            let q = match third {
                None => xy(p)?,
                Some(height) => xyz(p, height)?,
            };
            first.get_or_insert(q);
            if let Some(a) = prev {
                self.edge(a, q)?
            }
            prev = Some(q);
        }
        if let (true, Some(a), Some(b)) = (closed, prev, first) {
            self.edge(a, b)?;
        }
        Ok(())
    }
    fn polygon(&mut self, v: &mut Value) -> Result<()> {
        self.line(&mut v["ring"], true, None)?;
        let holes = rows(v, "holes")?;
        for h in &mut *holes {
            self.line(h, true, None)?;
        }
        holes.retain(|h| super::list(h).len() >= 3);
        Ok(())
    }
}
fn closure(v: &mut Value) -> Result<()> {
    match &v["closed"] {
        Value::Null | Value::Bool(false) => {
            v.as_object_mut().ok_or("invalid station row")?.remove("closed");
        }
        Value::Bool(true) => v["closed"] = json!({}),
        Value::Object(_) => {
            for field in ["from", "until", "note"] {
                if !v["closed"][field].is_null() && !v["closed"][field].is_string() {
                    return Err("invalid station closure");
                }
            }
        }
        _ => return Err("invalid station closure"),
    }
    Ok(())
}

fn common(v: &mut Value, key: &str) -> Result<()> {
    if key.is_empty() || v["key"] != key {
        return Err("wrong station key");
    }
    defaults(v, json!({"name":key,"built":"","attribution":[]}))?;
    for a in rows(v, "attribution")? {
        string(a)?
    }
    if !v["origin"].is_null() {
        let [lon, lat] = xy(&v["origin"])?;
        if lon.abs() > 180. || lat.abs() > 85. {
            return Err("invalid station origin");
        }
    }
    let numbers = &numbering()[key];
    let levels = rows(v, "levels")?;
    for l in &mut *levels {
        defaults(l, json!({"name":""}))?;
        let id = level(&mut l["id"])?;
        bound(&l["z"], 1000.)?;
        if !l["sh"].is_null() {
            bound(&l["sh"], 1000.)?;
        }
        l["number"] = numbers[id.to_string()].as_f64().unwrap_or(id).into();
    }
    levels.sort_by(|a, b| super::number(&a["id"]).total_cmp(&super::number(&b["id"])));
    if levels.windows(2).any(|p| super::number(&p[1]["id"]) - super::number(&p[0]["id"]) < 0.01) {
        return Err("duplicate station floor");
    }
    Ok(())
}
fn mesh(v: &Value) -> bool {
    let (p, i) = (super::list(&v["positions"]), super::list(&v["indices"]));
    p.len() >= 9
        && p.len() % 3 == 0
        && p.iter().all(|a| bound(a, 5000.).is_ok())
        && i.len() >= 3
        && i.len() % 3 == 0
        && i.iter().all(|a| super::index(a).is_some_and(|j| j < p.len() / 3))
}
fn width(v: &Value) -> Result<()> {
    if bound(v, 1000.)? < 0. {
        return Err("invalid station width");
    }
    Ok(())
}
fn node(v: &Value, n: usize) -> Result<usize> {
    super::index(v).filter(|i| *i < n).ok_or("invalid station node index")
}
pub fn model(mut v: Value, key: &str) -> Result<Value> {
    common(&mut v, key)?;
    xy(&v["origin"])?;
    let mut grid = Grid::default();
    if !v["graph"].is_object() {
        return Err("missing station graph");
    }
    let mut nodes = Vec::new();
    let mut bbox = [5000., 5000., -5000., -5000.];
    for p in v["graph"]["nodes"].as_array_mut().ok_or("missing station nodes")? {
        let q = xyz(p, false)?;
        for j in 0..2 {
            bbox[j] = f64::min(bbox[j], q[j]);
            bbox[j + 2] = f64::max(bbox[j + 2], q[j])
        }
        nodes.push(q);
    }
    let n = nodes.len();
    if v["bbox"].is_null() {
        v["bbox"] = if n == 0 { json!([-50, -50, 50, 50]) } else { json!(bbox) }
    }
    let bounds = <[f64; 4]>::deserialize(&v["bbox"]).map_err(|_| "invalid station bounds")?;
    if bounds.iter().any(|b| b.abs() > 5000.) || bounds[0] > bounds[2] || bounds[1] > bounds[3] {
        return Err("invalid station bounds");
    }
    for e in v["graph"]["edges"].as_array_mut().ok_or("missing station edges")? {
        let (a, b) = (node(&e["a"], n)?, node(&e["b"], n)?);
        if a == b {
            return Err("station self-loop");
        }
        grid.edge(nodes[a], nodes[b])?;
        defaults(e, json!({"kind":"walk","oneway":false,"name":"","outdoor":false,"inferred":false}))?;
        closure(e)?;
        if !e["len"].is_null() && bound(&e["len"], 10000.)? < 0. {
            return Err("negative station distance");
        }
        if !e["incline"].is_null() {
            bound(&e["incline"], 100.)?;
        }
        if !e["wheelchair"].is_null() && !e["wheelchair"].is_boolean() {
            return Err("invalid wheelchair flag");
        }
    }
    for u in rows(&mut v, "uics")? {
        string(u)?
    }
    for note in rows(&mut v, "notices")? {
        if note.is_string() {
            *note = json!({"text":note})
        }
        label(note, "text")?;
    }
    for k in ["areas", "tracks", "stops", "entrances", "pois", "props"] {
        for r in rows(&mut v, k)? {
            defaults(r, json!({"level":0,"name":""}))?;
            level(&mut r["level"])?;
            closure(r)?;
            match k {
                "areas" => {
                    grid.polygon(r)?;
                    if !matches!(r["kind"].as_str(), Some("floor" | "room" | "platform" | "plaza")) {
                        r["kind"] = json!("other")
                    }
                    for t in rows(r, "refs")? {
                        string(t)?
                    }
                }
                "tracks" => {
                    grid.line(&mut r["line"], false, None)?;
                    if !r["ref"].is_null() {
                        string(&mut r["ref"])?;
                    }
                }
                _ => {
                    xy(&r["xy"])?;
                    if matches!(k, "stops" | "entrances") {
                        node(&r["node"], n)?;
                    }
                    if k == "stops" {
                        for f in ["uic", "ref", "mode"] {
                            label(r, f)?
                        }
                        for j in rows(r, "nodes")? {
                            node(j, n)?;
                        }
                        if !r["at"].is_null() {
                            xy(&r["at"])?;
                        }
                    }
                    if k == "props" {
                        for f in ["ref", "mount"] {
                            label(r, f)?
                        }
                    }
                    if matches!(k, "pois" | "props") {
                        label(r, "kind")?;
                    }
                }
            }
        }
    }
    for c in rows(&mut v, "connectors")? {
        defaults(c, json!({"name":"","kind":"","width":2}))?;
        closure(c)?;
        width(&c["width"])?;
        if !c["xy"].is_null() {
            xy(&c["xy"])?;
        }
        for l in rows(c, "levels")? {
            level(l)?;
        }
        rows(c, "line")?;
        grid.line(&mut c["line"], false, Some(false))?;
    }
    for s in rows(&mut v, "sectors")? {
        label(s, "ref")?;
        label(s, "name")?;
        if !s["xy"].is_null() {
            xy(&s["xy"])?;
        }
        if !s["node"].is_null() {
            node(&s["node"], n)?;
        }
    }
    for s in rows(&mut v, "sectorSpans")? {
        label(s, "ref")?;
        label(s, "name")?;
        xy(&s["a"])?;
        xy(&s["b"])?;
        if !s["line"].is_null() {
            grid.line(&mut s["line"], false, None)?;
        }
    }
    let meshes = rows(&mut v, "shellMesh")?;
    meshes.retain(mesh);
    for m in meshes {
        defaults(m, json!({"name":"","kind":"roof"}))?;
    }
    Ok(v)
}

pub fn solid(mut v: Value, key: &str) -> Result<Value> {
    common(&mut v, key)?;
    let mut grid = Grid::default();
    for k in ["slabs", "walls", "rooms", "pins", "labels", "tracks", "shell", "connectors"] {
        for r in rows(&mut v, k)? {
            if !r.is_object() {
                return Err("invalid solid row");
            }
            if matches!(k, "slabs" | "walls" | "rooms" | "pins") {
                level(&mut r["level"])?;
            }
            if k == "tracks" {
                defaults(r, json!({"z":0}))?;
            }
            if !matches!(k, "shell" | "connectors") {
                bound(&r["z"], 1000.)?;
            }
            if matches!(k, "pins" | "labels") {
                bound(&r["x"], 5000.)?;
                bound(&r["y"], 5000.)?;
            }
            match k {
                "slabs" => {
                    for ring in rows(r, "rings")? {
                        grid.line(ring, true, None)?;
                    }
                }
                "tracks" | "walls" => {
                    if k == "walls" {
                        defaults(r, json!({"kind":"wall"}))?
                    }
                    grid.line(&mut r["line"], false, None)?;
                }
                "rooms" => {
                    defaults(r, json!({"name":"","kind":"room","height":2.6}))?;
                    bound(&r["height"], 1000.)?;
                    grid.line(&mut r["ring"], true, None)?;
                }
                "pins" => defaults(r, json!({"name":"","kind":"shop"}))?,
                "labels" => {
                    defaults(r, json!({"kind":"place"}))?;
                    label(r, "text")?;
                    if !r["ref"].is_null() {
                        string(&mut r["ref"])?;
                    }
                }
                "shell" => {
                    defaults(r, json!({"kind":"building","name":"","base":0,"top":10}))?;
                    bound(&r["base"], 1000.)?;
                    bound(&r["top"], 1000.)?;
                    grid.polygon(r)?;
                }
                _ => {
                    defaults(r, json!({"kind":"","width":1.5,"steep":false,"pts":[]}))?;
                    width(&r["width"])?;
                    if !r["steps"].is_null() && !super::index(&r["steps"]).is_some_and(|i| i <= 10000) {
                        return Err("invalid stair count");
                    }
                    if !r["xy"].is_null() {
                        xy(&r["xy"])?;
                    }
                    for z in rows(r, "zs")? {
                        bound(z, 1000.)?;
                    }
                    for l in rows(r, "levels")? {
                        level(l)?;
                    }
                    grid.line(&mut r["pts"], false, Some(true))?;
                }
            }
        }
    }
    if !v["av"].is_null() {
        for k in ["walls", "fills", "pillars", "canopies"] {
            for r in rows(&mut v["av"], k)? {
                defaults(r, json!({"level":0}))?;
                level(&mut r["level"])?;
                if !r["top"].is_null() {
                    bound(&r["top"], 1000.)?;
                }
                if k == "walls" {
                    grid.line(&mut r["line"], false, None)?
                } else {
                    grid.line(&mut r["ring"], true, None)?
                }
            }
        }
    }
    defaults(&mut v, json!({"trackBedDepths":{}}))?;
    let mut depths = json!({});
    for (k, d) in v["trackBedDepths"].as_object().unwrap() {
        let id = k.parse::<i32>().map_err(|_| "invalid track level")?;
        bound(d, 1000.)?;
        depths[id.to_string()] = d.clone();
    }
    v["trackBedDepths"] = depths;
    Ok(v)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn all_published_stations() {
        let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../data/stations3d");
        for f in std::fs::read_dir(&dir).unwrap() {
            let path = f.unwrap().path();
            let name = path.file_name().unwrap().to_str().unwrap();
            if name == "_fixture.js" || !name.ends_with(".js") || name.contains("index") {
                continue;
            }
            let key = name.split('.').next().unwrap();
            let raw = payload(&std::fs::read_to_string(&path).unwrap()).unwrap();
            let read = if name.ends_with(".solid.js") { solid } else { model };
            read(raw, key).unwrap_or_else(|e| panic!("{name}: {e}"));
        }
    }
}
