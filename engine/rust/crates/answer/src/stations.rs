//! A model can refine a change between two known train platforms. Only the
//! public station graph is cached, never a passenger's preferences or times.
use crate::pb::{self, station_walk::End};
use anyhow::{ensure, Context, Result};
use flate2::read::DeflateDecoder;
use kante_core::{time, StairsPref, WalkProfile};
use kante_ways::identity::{platform_changed, split_platform, station_uic};
use kante_ways::{Change, Limits, Prefs, Station};
use parking_lot::Mutex;
use rustc_hash::FxHashMap;
use serde_json::{json, Value};
use std::collections::VecDeque;
use std::io::Read as _;
use std::sync::{Arc, OnceLock};

// PlanMemo lives for a single request with one walking profile. Share duplicate
// searches between its parallel journeys, including unsuccessful searches.
type RouteKey = (time::Date, String, [(String, pb::Coord); 2]);
pub(crate) type Measurements = Mutex<FxHashMap<RouteKey, Arc<OnceLock<Option<u32>>>>>;

type Entry = Arc<OnceLock<Option<Model>>>;
include!(concat!(env!("OUT_DIR"), "/stations.rs"));

fn inflate_bytes(bytes: &[u8]) -> Result<Vec<u8>> {
    let mut data = Vec::with_capacity(bytes.len() * 4);
    DeflateDecoder::new(bytes).read_to_end(&mut data)?;
    Ok(data)
}

/// Full release builds check every graph, leaving the runtime cache cold.
pub fn validate() -> Result<()> {
    for &(key, bytes) in MODELS {
        Model::read_bin(&inflate_bytes(bytes)?).with_context(|| format!("invalid station graph {key}.js"))?;
    }
    Ok(())
}

#[derive(Default)]
pub struct Stations {
    recent: Mutex<VecDeque<(&'static str, Entry)>>,
    #[cfg(test)]
    pub(crate) reads: Arc<std::sync::atomic::AtomicUsize>,
}

impl Stations {
    fn load(&self, key: &str) -> Result<Model> {
        #[cfg(test)]
        self.reads.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let i = MODELS.binary_search_by_key(&key, |entry| entry.0).ok().context("missing station")?;
        Model::read_bin(&inflate_bytes(MODELS[i].1)?)
    }

    // Parallel journeys share one load. Reading, decoding and routing never hold the cache lock.
    fn entry(&self, key: &'static str) -> Entry {
        let mut cache = self.recent.lock();
        let pair = cache
            .iter()
            .position(|(k, _)| *k == key)
            .and_then(|i| cache.remove(i))
            .unwrap_or_else(|| (key, Entry::default()));
        let cell = pair.1.clone();
        cache.push_front(pair);
        cache.truncate(8);
        cell
    }

    pub(crate) fn seconds(
        &self,
        off: &pb::StopCall,
        on: &pb::StopCall,
        profile: &WalkProfile,
        memo: Option<&Measurements>,
    ) -> Option<u32> {
        let (a, b) = (off.quay.as_ref()?, on.quay.as_ref()?);
        let precise = |q: &pb::Quay| {
            q.precision() == pb::QuayPrecision::Edge
                && q.noun() == pb::QuayNoun::Track
                && q.pos.is_some()
                && !q.label.is_empty()
        };
        if a.station_id != b.station_id
            || !platform_changed(&a.label, &b.label)
            || !precise(a)
            || !precise(b)
            || off.skipped
            || on.skipped
        {
            return None;
        }
        let uic = station_uic(&a.station_id)?;
        let i = INDEX.binary_search_by_key(&uic.as_str(), |entry| entry.0).ok()?;
        let key = INDEX[i].1;
        // One day controls closures for the entire search. Don't guess which
        // side of midnight a traveller will walk on during a long stay.
        let day = time::from_unix(off.arr?.into()).0;
        if day != time::from_unix(on.dep?.into()).0 {
            return None;
        }
        let route = || {
            let cell = self.entry(key);
            let model = cell
                .get_or_init(|| match self.load(key) {
                    Ok(model) => Some(model),
                    Err(e) => {
                        eprintln!("station model {key}: {e}");
                        None
                    }
                })
                .as_ref()?;
            let prefs = Prefs {
                timed: false,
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
        };
        let Some(memo) = memo else { return route() };
        let key = (day, uic.clone(), [(a.label.clone(), a.pos?), (b.label.clone(), b.pos?)]);
        let result = memo.lock().entry(key).or_default().clone();
        *result.get_or_init(route)
    }

    pub(crate) fn assess(
        &self,
        before: &pb::RideLeg,
        after: &pb::RideLeg,
        profile: &WalkProfile,
        c: &mut pb::SaidChange,
        memo: Option<&Measurements>,
    ) -> Option<()> {
        let (off, on) = (before.to.as_ref()?, after.from.as_ref()?);
        let duration_s = self.seconds(off, on, profile, memo)?;
        let walk = pb::StationWalk {
            station_id: off.quay.as_ref()?.station_id.clone(),
            alight: Some(End::of(&before.trip_id, &before.service_date, off)?),
            board: Some(End::of(&after.trip_id, &after.service_date, on)?),
            duration_s,
            spare_s: 0,
        };
        Box::new(walk).apply(c)
    }
}

impl End {
    fn of(trip: &str, date: &str, call: &pb::StopCall) -> Option<Self> {
        let q = call.quay.as_ref()?;
        if q.precision() != pb::QuayPrecision::Edge
            || q.noun() != pb::QuayNoun::Track
            || q.level.is_some_and(|l| (l * 2.).fract() != 0.)
        {
            return None;
        }
        Some(Self {
            trip_id: trip.into(),
            service_date: date.into(),
            seq: call.seq,
            quay_id: q.id.clone(),
            sloid: q.sloid.clone(),
            label: q.label.clone(),
            sectors: q.sectors.clone().unwrap_or_default(),
            pos: Some(q.pos?),
            level_x2: q.level.map(|l| (l * 2.) as i32),
        })
    }

    fn still_at(&self, station: &str, ride: &pb::HeldRide, call: &pb::StopCall, news: bool) -> bool {
        !call.skipped
            && self.seq == call.seq
            && self.trip_id == ride.trip_id
            && self.service_date == ride.service_date
            && !self.label.is_empty()
            && self.pos.is_some()
            && (!news
                || (call.quay.as_ref().is_some_and(|q| q.station_id == station)
                    && Self::of(&ride.trip_id, &ride.service_date, call).as_ref() == Some(self)))
    }
}

impl pb::StationWalk {
    /// Use only the published walk to decide whether the connection stands.
    /// Apply the same measurement rule on Plan and each subsequent Refresh.
    fn apply(mut self: Box<Self>, c: &mut pb::SaidChange) -> Option<()> {
        let room = i64::from(c.tight_over_s?) + crate::said::TIGHT_S;
        let timing = Change {
            room_s: room as f64,
            walk_s: self.duration_s.into(),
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
        // The apps still need the published spare for a late arrival at a via.
        self.spare_s = timing.spare as i32;
        c.station_walk = Some(self);
        Some(())
    }

    pub(crate) fn refresh(
        previous: &pb::SaidChange,
        (a, first, a_news): &(pb::RideLeg, &pb::HeldRide, bool),
        (b, second, b_news): &(pb::RideLeg, &pb::HeldRide, bool),
        published_s: i32,
        c: &mut pb::SaidChange,
    ) -> Option<()> {
        let walk = previous.station_walk.as_ref()?;
        let (alight, board) = (walk.alight.as_ref()?, walk.board.as_ref()?);
        let (off, on) = (a.to.as_ref()?, b.from.as_ref()?);
        let day = |t: u32| time::from_unix(t.into()).0;
        let planned = day(first.arr?);
        let (arr, dep) = (first.last_arr.or(first.arr)?, second.last_dep.or(second.dep)?);
        // Last calls are raw forecasts. The assessment keeps them in stop
        // order, so check both walks against its room when forecasts cross.
        let last_room = i64::from(previous.tight_over_s?) + crate::said::TIGHT_S;
        // The echoed measurement alone is never evidence of a valid change.
        // A new call without a quay is different from no news of that call.
        if !(1..=86_400).contains(&walk.duration_s)
            || station_uic(&walk.station_id).is_none()
            || !platform_changed(&alight.label, &board.label)
            || a.cancelled
            || b.cancelled
            || previous.stay_s != c.stay_s
            || i64::from(previous.spare_s?) + i64::from(published_s) != last_room
            || previous.missed_over_s.is_some_and(|s| i64::from(s) != last_room)
            || i64::from(walk.spare_s) + i64::from(walk.duration_s) != last_room
            || [second.dep?, arr, dep, off.arr?, on.dep?].into_iter().any(|t| day(t) != planned)
            || !alight.still_at(&walk.station_id, first, off, *a_news)
            || !board.still_at(&walk.station_id, second, on, *b_news)
        {
            return None;
        }
        walk.clone().apply(c)
    }
}

struct Model {
    graph: Station,
    origin: [f64; 2],
    tracks: FxHashMap<(String, String), Option<usize>>,
}
impl Model {
    fn read_bin(data: &[u8]) -> Result<Self> {
        ensure!(data.len() >= 16, "station model truncated");
        let origin = [
            f64::from_le_bytes(data[0..8].try_into().unwrap()),
            f64::from_le_bytes(data[8..16].try_into().unwrap()),
        ];
        let mut at = 16usize;
        let get_u32 = |at: &mut usize| -> Result<u32> {
            let (mut val, mut shift) = (0u32, 0u32);
            loop {
                let b = *data.get(*at).context("station model truncated")?;
                *at += 1;
                val |= ((b & 0x7f) as u32) << shift;
                if b < 0x80 {
                    return Ok(val);
                }
                shift += 7;
                ensure!(shift < 32, "station model varint overflow");
            }
        };
        let get_str = |at: &mut usize| -> Result<String> {
            let n = get_u32(at)? as usize;
            let s = data.get(*at..*at + n).context("station model truncated str")?;
            *at += n;
            Ok(std::str::from_utf8(s)?.to_owned())
        };
        let n_tracks = get_u32(&mut at)? as usize;
        let mut tracks = FxHashMap::with_capacity_and_hasher(n_tracks, Default::default());
        for _ in 0..n_tracks {
            let uic = get_str(&mut at)?;
            let label = get_str(&mut at)?;
            let raw = get_u32(&mut at)?;
            tracks.insert((uic, label), (raw != u32::MAX).then_some(raw as usize));
        }
        let graph = Station::decode_bin(&data[at..]).map_err(anyhow::Error::msg)?;
        ensure!(graph.has_complete_edges(), "missing or invalid station edges");
        Ok(Self { graph, origin, tracks })
    }

    #[cfg(test)]
    fn read(key: &str, data: &str) -> Result<Self> {
        let m = kante_ways::file::payload(data)
            .and_then(|v| kante_ways::file::model(v, key))
            .map_err(anyhow::Error::msg)?;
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
        ensure!(graph.has_complete_edges(), "missing or invalid station edges");
        Ok(Self { graph, origin, tracks })
    }

    fn end(&self, uic: &str, q: &pb::Quay) -> Option<(Value, usize)> {
        let i = (*self.tracks.get(&(uic.into(), split_platform(&q.label).0.into()))?)?;
        let p = q.pos?;
        let [lon, lat] = self.origin;
        // data/stations3d/SCHEMA.md: the model's local metres.
        let x = (p.lon() - lon) * 111_320. * lat.to_radians().cos();
        let y = (p.lat() - lat) * 110_540.;
        Some((json!({"stop":{"uic":uic,"ref":q.label,"at":[x,y]}}), i))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::{BTreeMap, BTreeSet};

    #[test]
    fn every_bundled_graph_matches_its_source() -> Result<()> {
        let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../data/stations3d");
        let source = std::fs::read_to_string(dir.join("index.js"))?;
        let (_, text) = source.split_once("window.STATION3D_INDEX = ").unwrap();
        let expected: BTreeMap<&str, &str> = serde_json::from_str(text.trim().trim_end_matches(';'))?;
        assert_eq!(INDEX, expected.iter().map(|(&uic, &key)| (uic, key)).collect::<Vec<_>>());
        let keys = expected.values().copied().collect::<BTreeSet<_>>();
        assert_eq!(MODELS.iter().map(|e| e.0).collect::<Vec<_>>(), keys.into_iter().collect::<Vec<_>>());
        for &(key, bytes) in MODELS {
            let src = std::fs::read_to_string(dir.join(format!("{key}.js")))?;
            let expected = Model::read(key, &src)?;
            let actual = Model::read_bin(&inflate_bytes(bytes)?)?;
            assert_eq!(actual.origin, expected.origin, "{key}: origin");
            assert_eq!(actual.tracks, expected.tracks, "{key}: tracks");
            assert_eq!(actual.graph.encode_bin(), expected.graph.encode_bin(), "{key}: graph");
        }
        validate()
    }

    #[test]
    fn incomplete_station_graphs_are_invalid() {
        for graph in [
            json!({"edges":[]}),
            json!({"edges":[{"a":0,"b":1}]}),
            json!({"nodes":[[0,0,0],[1,0,0]], "edges":[{"a":0,"b":1},{"a":1,"b":2}]}),
        ] {
            let model = json!({"key":"zurich", "origin":[0,0], "stops":[], "graph":graph});
            assert!(Model::read("zurich", &format!(r#"station["zurich"] = {model};"#)).is_err());
        }
    }
}
