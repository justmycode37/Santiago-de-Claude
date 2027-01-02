use anyhow::{ensure, Context, Result};
use kante_ways::Station;
use serde_json::Value;

#[derive(serde::Serialize, serde::Deserialize)]
pub struct Model {
    pub graph: Station,
    pub origin: [f64; 2],
    pub tracks: std::collections::BTreeMap<(String, String), Option<usize>>,
}
impl Model {
    pub fn read(key: &str, data: &str) -> Result<Self> {
        let m = kante_ways::file::payload(data)
            .and_then(|v| kante_ways::file::model(v, key))
            .map_err(anyhow::Error::msg)?;
        let origin = serde_json::from_value(m["origin"].clone())?;
        let mut tracks: std::collections::BTreeMap<(String, String), Option<usize>> =
            std::collections::BTreeMap::default();
        let stops = m["stops"].as_array().context("missing stops")?;
        for (i, s) in stops.iter().enumerate() {
            let (Some(uic), Some(label)) = (s["uic"].as_str(), s["ref"].as_str()) else { continue };
            if s["mode"] == "train" && !label.is_empty() && label.bytes().all(|c| c.is_ascii_digit()) {
                tracks.entry((uic.into(), label.into())).and_modify(|p| *p = None).or_insert(Some(i));
            }
        }
        // A combined designation such as Zürich's 41/42 is usable only if
        // both tracks share a platform and neither has its own closure.
        for area in m["areas"].as_array().into_iter().flatten().filter(|a| a["kind"] == "platform") {
            let Some([a, b]) = area["refs"].as_array().map(Vec::as_slice) else { continue };
            let (Some(a), Some(b)) = (a.as_str(), b.as_str()) else { continue };
            for uic in m["uics"].as_array().into_iter().flatten().filter_map(Value::as_str) {
                let open = |label: &str| {
                    tracks.get(&(uic.into(), label.into())).copied().flatten().filter(|&i| stops[i]["closed"].is_null())
                };
                if let (Some(i), Some(_)) = (open(a), open(b)) {
                    tracks.insert((uic.into(), format!("{a}/{b}")), Some(i));
                }
            }
        }
        let graph = Station::new(&m).map_err(anyhow::Error::msg)?;
        ensure!(graph.has_complete_edges(), "missing or invalid station edges");
        Ok(Self { graph, origin, tracks })
    }
}
