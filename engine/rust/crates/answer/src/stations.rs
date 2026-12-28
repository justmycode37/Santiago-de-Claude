//! A model can refine a change between two known train platforms. Only the
//! public station graph is cached, never a passenger's preferences or times.
use crate::pb;
use anyhow::{ensure, Context, Result};
use kante_core::{time, StairsPref, WalkProfile};
use kante_ways::{Change, Limits, Prefs, Station};
use parking_lot::Mutex;
use rustc_hash::FxHashMap;
use serde_json::{json, Value};
use std::collections::VecDeque;
use std::sync::{Arc, OnceLock};

type Entry = Arc<OnceLock<Option<Model>>>;
type Read = dyn Fn(&str) -> Result<String> + Send + Sync;
pub struct Stations {
    index: FxHashMap<String, String>,
    read: Box<Read>,
    recent: Mutex<VecDeque<(String, Entry)>>,
}

impl Stations {
    pub fn new(index: &str, read: impl Fn(&str) -> Result<String> + Send + Sync + 'static) -> Result<Self> {
        let (_, data) = index.split_once("window.STATION3D_INDEX = ").context("missing station index")?;
        let index: FxHashMap<String, String> = serde_json::from_str(data.trim().trim_end_matches(';'))?;
        ensure!(
            index.values().all(|s| !s.is_empty() && s.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-')),
            "invalid station model name"
        );
        Ok(Self { index, read: Box::new(read), recent: Mutex::default() })
    }

    // Parallel journeys share one load. Reading, decoding and routing never hold the cache lock.
    fn entry(&self, key: &str) -> Entry {
        let mut cache = self.recent.lock();
        let pair = cache
            .iter()
            .position(|(k, _)| k == key)
            .and_then(|i| cache.remove(i))
            .unwrap_or_else(|| (key.to_owned(), Entry::default()));
        let cell = pair.1.clone();
        cache.push_front(pair);
        cache.truncate(8);
        cell
    }

    fn seconds(&self, off: &pb::StopCall, on: &pb::StopCall, profile: &WalkProfile) -> Option<u32> {
        let (a, b) = (off.quay.as_ref()?, on.quay.as_ref()?);
        let precise = |q: &pb::Quay| {
            q.precision() == pb::QuayPrecision::Edge
                && q.noun() == pb::QuayNoun::Track
                && q.pos.is_some()
                && !q.label.is_empty()
        };
        if a.station_id != b.station_id || a.label == b.label || !precise(a) || !precise(b) || off.skipped || on.skipped
        {
            return None;
        }
        let id = a.station_id.strip_prefix("st:Parentch:1:sloid:")?;
        if id.len() > 5 || !id.bytes().all(|c| c.is_ascii_digit()) {
            return None;
        }
        let uic = (8_500_000 + id.parse::<u32>().ok()?).to_string();
        let key = self.index.get(&uic)?;
        // One day controls closures for the entire search. Don't guess which
        // side of midnight a traveller will walk on during a long stay.
        let day = time::from_unix(off.arr?.into()).0;
        if day != time::from_unix(on.dep?.into()).0 {
            return None;
        }
        let cell = self.entry(key);
        let model = cell
            .get_or_init(|| match (self.read)(key).and_then(|data| Model::read(key, &data)) {
                Ok(model) => Some(model),
                Err(e) => {
                    eprintln!("station model {key}: {e}");
                    None
                }
            })
            .as_ref()?;
        let prefs = Prefs {
            day: time::fmt_date(day),
            walk_kmh: Some(f64::from(profile.speed_mps) * 3.6),
            wheelchair: profile.wheelchair,
            step_free: profile.stairs == StairsPref::Never,
            fewer_stairs: profile.stairs == StairsPref::Avoid,
            no_escalators: !profile.escalators,
        };
        let (from, i) = model.end(&uic, a)?;
        let (to, j) = model.end(&uic, b)?;
        if i == j {
            return None;
        }
        let r = model.graph.route(&from, &to, &prefs).ok()?;
        // Station::route can also draw partial, relaxed or whole-platform alternatives.
        (!r.blocked
            && r.relaxed.is_empty()
            && r.src_cand.at
            && r.dst_cand.at
            && r.src_cand.stop == Some(i)
            && r.dst_cand.stop == Some(j)
            && r.seconds > 0)
            .then_some(r.seconds)
    }

    /// Keep the walk which admitted the journey for Refresh. Its limits decide
    /// whether a longer measured walk may actually rule out this connection.
    pub(crate) fn assess(
        &self,
        off: &pb::StopCall,
        on: &pb::StopCall,
        profile: &WalkProfile,
        c: &mut pb::SaidChange,
    ) -> Option<()> {
        let room = i64::from(on.dep?) - i64::from(off.arr?) - i64::from(c.stay_s);
        let timing = Change {
            room_s: room as f64,
            walk_s: self.seconds(off, on, profile)?.into(),
            said: Some(Limits {
                spare_s: c.spare_s.map(f64::from),
                tight_over_s: c.tight_over_s.map(f64::from),
                missed_over_s: c.missed_over_s.map(f64::from),
            }),
            ..Default::default()
        }
        .timing();
        c.level = match timing.level {
            "ok" => pb::ChangeLevel::Ok,
            "tight" => pb::ChangeLevel::Tight,
            "missed" => pb::ChangeLevel::Missed,
            _ => return None,
        } as i32;
        c.spare_s = Some(timing.spare as i32);
        Some(())
    }
}

struct Model {
    graph: Station,
    origin: [f64; 2],
    tracks: FxHashMap<(String, String), Option<usize>>,
}
impl Model {
    fn read(key: &str, data: &str) -> Result<Self> {
        let (_, data) = data.split_once("] = ").context("missing station model")?;
        let m: Value = serde_json::from_str(data.trim().trim_end_matches(';'))?;
        ensure!(m["key"] == key, "wrong station model");
        let origin = serde_json::from_value(m["origin"].clone())?;
        let mut tracks: FxHashMap<(String, String), Option<usize>> = FxHashMap::default();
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
        Ok(Self { graph, origin, tracks })
    }

    fn end(&self, uic: &str, q: &pb::Quay) -> Option<(Value, usize)> {
        let i = (*self.tracks.get(&(uic.into(), q.label.clone()))?)?;
        let p = q.pos?;
        let [lon, lat] = self.origin;
        // data/stations3d/SCHEMA.md: the model's local metres.
        let x = (p.lon() - lon) * 111_320. * lat.to_radians().cos();
        let y = (p.lat() - lat) * 110_540.;
        Some((json!({"stop":{"uic":uic,"ref":q.label,"at":[x,y]}}), i))
    }
}
