//! swisstopo's signed hiking routes and heights (api3.geo.admin.ch): what to ask, and how to read the answers.
use super::trail::{join, sign, sound_height, title, Hike, Point, Trail, MAX_SAMPLES};
use super::wire::Row;
use crate::sports::area::is_place;
use crate::sports::wire::{Bounds, Ll};
use form_urlencoded::Serializer;
use regex::Regex;
use serde_json::{json, Value};
use std::sync::LazyLock;

const API: &str = "https://api3.geo.admin.ch/rest/services";
const LAYER: &str = "ch.astra.wanderland";

fn query(of: &[(&str, &str)]) -> String {
    Serializer::new(String::new()).extend_pairs(of).finish()
}
pub(super) fn in_view(b: &Bounds, lang: &str) -> String {
    let b = b.map(|v| format!("{v:.5}")).join(",");
    let layers = format!("all:{LAYER}");
    let q = query(&[
        ("geometry", &b),
        ("geometryType", "esriGeometryEnvelope"),
        ("layers", &layers),
        ("mapExtent", &b),
        ("imageDisplay", "800,600,96"),
        ("tolerance", "0"),
        ("sr", "4326"),
        ("returnGeometry", "false"),
        ("limit", "50"),
        ("lang", lang),
    ]);
    format!("{API}/api/MapServer/identify?{q}")
}
pub(super) fn by_name(text: &str, lang: &str) -> String {
    let q = [("type", "featuresearch"), ("features", LAYER), ("searchText", text), ("sr", "4326"), ("limit", "30")];
    format!("{API}/api/SearchServer?{}&{}", query(&q), query(&[("lang", lang)]))
}
pub(super) fn route(id: &str, lang: &str) -> String {
    let q = query(&[("geometryFormat", "geojson"), ("sr", "4326"), ("lang", lang)]);
    format!("{API}/api/MapServer/{LAYER}/{id}?{q}")
}
/// The address and the form to post.
pub(super) fn heights(trail: &Trail) -> (String, String) {
    let line: Vec<_> = trail.outline().into_iter().map(|i| lv95(trail.points[i].ll)).collect();
    let line = json!({"type":"LineString","coordinates":line}).to_string();
    let form = query(&[("geom", &line), ("sr", "2056"), ("nb_points", &MAX_SAMPLES.to_string())]);
    (format!("{API}/profile.json"), form)
}
/// Swiss coordinates (swisstopo's approximation, within a metre).
pub(super) fn lv95(p: Ll) -> [f64; 2] {
    let (f, l) = ((p[1] * 3600. - 169_028.66) / 10_000., (p[0] * 3600. - 26_782.5) / 10_000.);
    let e = 2_600_072.37 + 211_455.93 * l - 10_938.51 * l * f - 0.36 * l * f * f - 44.54 * l.powi(3);
    let n = 1_200_147.07 + 308_807.95 * f + 3745.25 * l * l + 76.63 * f * f - 194.56 * l * l * f + 119.79 * f.powi(3);
    [(e * 10.).round() / 10., (n * 10.).round() / 10.]
}

/// An id that can stand in an address: "38.01".
pub(super) fn is_id(id: &str) -> bool {
    (1..=64).contains(&id.len()) && id.bytes().all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b))
}
/// "Trans Swiss Trail <b>…</b>" → a row.
fn row(id: &Value, label: &Value) -> Option<Row> {
    static MARKS: LazyLock<Regex> = LazyLock::new(|| Regex::new("<[^>]*>").expect("a fixed pattern"));
    // (strings in one answer and numbers in another)
    let id = id.as_str().map_or_else(|| id.to_string(), String::from);
    let (name, stretch) = title(&MARKS.replace_all(label.as_str()?, ""));
    let id = is_id(&id).then(|| format!("s:{id}"))?;
    Some(Row { sign: sign(&id), id, name, stretch, ..Row::default() })
}
/// The routes in view or by name, each once.
pub(super) fn rows(text: &str) -> Option<Vec<Row>> {
    let all: Value = serde_json::from_str(text).ok()?;
    let mut out: Vec<Row> = vec![];
    for r in all.get("results")?.as_array()? {
        let found = match r.get("attrs") {
            Some(a) => row(&a["featureId"], &a["label"]),
            None => row(&r["featureId"], &r["attributes"]["label"]),
        };
        out.extend(found.filter(|f| !out.iter().any(|o| o.id == f.id)));
    }
    Some(out)
}
pub(super) fn hike(text: &str, id: &str) -> Option<Hike> {
    let all: Value = serde_json::from_str(text).ok()?;
    let (shape, label) = (&all["feature"]["geometry"], &all["feature"]["properties"]["label"]);
    let line = |l: &Value| -> Vec<Ll> {
        let at = |p: &Value| Some(Ll([p.get(0)?.as_f64()?, p.get(1)?.as_f64()?])).filter(|p| is_place(*p));
        l.as_array().into_iter().flatten().filter_map(at).collect()
    };
    let lines = &shape["coordinates"];
    let parts = match shape["type"].as_str()? {
        "LineString" => vec![line(lines)],
        _ => lines.as_array()?.iter().map(line).collect(),
    };
    let points: Vec<_> = join(parts).into_iter().map(|ll| Point { ll, height: None }).collect();
    let r = row(&json!(id), label)?;
    let trail = Trail { points, ..Trail::default() };
    (trail.points.len() > 1).then_some(Hike { id: r.id, name: r.name, stretch: r.stretch, trail })
}
/// The heights, each with its share of the way.
pub(super) fn heights_read(text: &str) -> Option<Vec<(f64, f64)>> {
    let all: Vec<Value> = serde_json::from_str(text).ok()?;
    let whole = all.last().and_then(|p| p["dist"].as_f64()).unwrap_or(0.);
    let each = all.iter().enumerate().filter_map(|(i, p)| {
        let h = ["COMB", "DTM2", "DTM25"].iter().find_map(|k| p["alts"][k].as_f64()).and_then(sound_height)?;
        let share = if whole > 0. { p["dist"].as_f64().unwrap_or(0.) / whole } else { i as f64 / all.len() as f64 };
        Some((share.clamp(0., 1.), h))
    });
    Some(each.collect())
}
