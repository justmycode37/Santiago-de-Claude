//! Shared validation for all offline cards. The native hosts keep protobufs
//! on disk. Only structural metadata crosses the rules bridge for those.
use serde::Deserialize;
use serde_json::{json, Value};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Layout {
    // A null entry is a walk. A ride must identify a service and its day.
    legs: Vec<Option<[String; 2]>>,
    held: Vec<bool>,
    #[serde(default)]
    ranges: Vec<[usize; 2]>,
    #[serde(default)]
    board: bool,
    #[serde(default)]
    live: bool,
    flags: Option<u8>,
    #[serde(default)]
    full: bool,
    saved_dep: Option<u32>,
    dep: Option<u32>,
    boarding: Option<u32>,
    identity: Option<[String; 2]>,
}
impl Layout {
    pub(super) fn answer(self) -> Option<Value> {
        if self.legs.is_empty()
            || self.legs.len() != self.held.len()
            || self.identity.is_some_and(|[a, b]| a.is_empty() || a != b)
        {
            return None;
        }
        let mut first = None;
        for (i, (l, held)) in self.legs.iter().zip(&self.held).enumerate() {
            if l.is_some() != *held {
                return None;
            }
            if let Some([id, day]) = l {
                if id.trim().is_empty() || day.trim().is_empty() {
                    return None;
                }
                first.get_or_insert(i);
            }
        }
        let first = if self.full && !self.board { first.unwrap_or_default() } else { first? };
        let mut board = self.board || self.saved_dep.is_some_and(|s| Some(s) != self.dep && Some(s) == self.boarding);
        let mut live = self.live;
        if let Some(flags) = self.flags {
            if flags > 3 {
                return None;
            }
            board = flags & 2 != 0;
            live = flags & 1 != 0;
        }
        // A full plan contains geometry. Drop the private access leg and rebase
        // the service assessment. Compact cards keep only anonymous walk durations.
        let skip = if board && self.full { first } else { 0 };
        let mut ranges = vec![];
        let mut previous = None;
        for [a, b] in self.ranges {
            if a > b
                || b >= self.legs.len()
                || self.legs[a].is_none()
                || self.legs[b].is_none()
                || previous.is_some_and(|v| v >= a)
            {
                return None;
            }
            ranges.push([a - skip, b - skip]);
            previous = Some(b);
        }
        Some(
            json!({"skip":skip,"ranges":ranges,"board":board,"live":live,"flags": u8::from(live) | u8::from(board)<<1}),
        )
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Snapshot {
    Read(String),
    Write { plan: Value, previous: Option<String> },
}

fn pick(v: &Value, fields: &[&str]) -> Value {
    Value::Object(fields.iter().filter_map(|&k| v.get(k).map(|v| (k.to_owned(), v.clone()))).collect())
}
fn stop(v: &Value) -> Option<Value> {
    let mut c = pick(v, &["seq", "arr", "dep", "aimedArr", "aimedDep"]);
    u32::try_from(c["seq"].as_u64()?).ok()?;
    c["quay"] = pick(&v["quay"], &["stationName", "label"]);
    Some(c)
}
fn compact(plan: Value) -> Option<Value> {
    let mut out = pick(&plan, &["dep", "arr", "station", "said"]);
    let dep = u32::try_from(out["dep"].as_u64()?).ok()?;
    let arr = u32::try_from(out["arr"].as_u64()?).ok()?;
    if dep > arr {
        return None;
    }
    let mut legs = vec![];
    let mut services = vec![];
    let mut held = vec![];
    for leg in plan["legs"].as_array()? {
        let v = &leg["kind"]["value"];
        let kind = leg["kind"]["case"].as_str()?;
        let value = match kind {
            "walk" => {
                services.push(None);
                held.push(false);
                pick(v, &["kind", "dep", "durationS", "distanceM", "door"])
            }
            "ride" => {
                let id = v["tripId"].as_str()?;
                let day = v["serviceDate"].as_str()?;
                services.push(Some([id.to_owned(), day.to_owned()]));
                held.push(true);
                let mut ride = pick(v, &["tripId", "serviceDate", "stayOnBoard", "onboard", "cancelled"]);
                ride["line"] = pick(&v["line"], &["mode", "name", "category", "operator"]);
                ride["from"] = stop(&v["from"])?;
                ride["to"] = stop(&v["to"])?;
                ride["intermediate"] = json!([]);
                let known = &v["known"];
                if let Some(calls) = known["trip"]["calls"].as_array() {
                    let at = known["at"].as_f64()?;
                    let filtered = calls
                        .iter()
                        .filter(|c| c["seq"] == ride["from"]["seq"] || c["seq"] == ride["to"]["seq"])
                        .map(stop)
                        .collect::<Option<Vec<_>>>()?;
                    if filtered.len() > 2 || at < 0. {
                        return None;
                    }
                    ride["known"] = json!({"at":known["at"],"trip":{"tripId":id,"serviceDate":day,
                        "cancelled":ride["cancelled"],"calls":filtered}});
                }
                ride
            }
            _ => return None,
        };
        legs.push(json!({"kind":{"case":kind,"value":value}}));
    }
    let ranges = out["said"]["rides"]
        .as_array()
        .into_iter()
        .flatten()
        .map(|r| Some([usize::try_from(r["firstLeg"].as_u64()?).ok()?, usize::try_from(r["lastLeg"].as_u64()?).ok()?]))
        .collect::<Option<Vec<_>>>()?;
    Layout {
        legs: services,
        held,
        ranges,
        board: out["station"].as_bool()?,
        live: false,
        flags: None,
        full: false,
        saved_dep: None,
        dep: Some(dep),
        boarding: None,
        identity: None,
    }
    .answer()?;
    out["legs"] = Value::Array(legs);
    Some(out)
}

fn without_poll_times(mut plan: Value) -> Value {
    if let Some(legs) = plan["legs"].as_array_mut() {
        for leg in legs {
            if let Some(k) = leg.pointer_mut("/kind/value/known").and_then(Value::as_object_mut) {
                k.remove("at");
            }
        }
    }
    plan
}
impl Snapshot {
    pub(super) fn answer(self) -> Option<Value> {
        match self {
            Self::Read(raw) => compact(serde_json::from_str(&raw).ok()?),
            Self::Write { plan, previous } => {
                let next = compact(plan)?;
                if let Some(old) = previous {
                    if serde_json::from_str::<Value>(&old)
                        .ok()
                        .is_some_and(|v| without_poll_times(v) == without_poll_times(next.clone()))
                    {
                        return Some(Value::String(old));
                    }
                }
                Some(Value::String(next.to_string()))
            }
        }
    }
}
