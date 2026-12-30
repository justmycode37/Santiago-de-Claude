//! Edits own individual records, never a filtered view. A failed or partial read
//! must not turn into a replacement empty file. Unknown records survive unchanged.
use super::{Identity, Row, Via};
use kante_share::End;
use serde::Deserialize;
use serde_json::{json, Value};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct File {
    v: u8,
    items: Vec<Value>,
}

#[derive(Clone, Copy, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
enum Format {
    Web,
    Android,
    Ios,
}

impl Format {
    fn end(self, e: &Value) -> Option<End> {
        let title = e.get("title")?.as_str()?;
        if title.trim().is_empty() || e.get("subtitle").is_some_and(|s| !s.is_string()) {
            return None;
        }
        let (lon, lat, id) = if self == Self::Ios {
            (e["longitude"].as_f64()?, e["latitude"].as_f64()?, e.get("kanteID"))
        } else {
            let [x, y] = e["lngLat"].as_array()?.as_slice() else { return None };
            (x.as_f64()?, y.as_f64()?, e.get("kanteId"))
        };
        if id.is_some_and(|id| !id.is_string()) {
            return None;
        }
        Some(End { lat: Some(lat), lon: Some(lon), id: id.and_then(Value::as_str).map(str::to_owned), title: None })
    }

    fn identity(self, j: &Value) -> Option<Identity> {
        let mut via = vec![];
        let point = |p: &Value| -> Option<Via> {
            let end = self.end(if self == Self::Ios { &p["place"] } else { p })?;
            Some(Via { end, stay: u32::try_from(p["stayS"].as_u64()?).ok()? })
        };
        if self == Self::Ios {
            if let Some(v) = j.get("via") {
                via.push(point(v)?);
                if let Some(more) = v.get("more") {
                    for p in more.as_array()? {
                        if p.get("more").is_some() || via.len() >= 3 {
                            return None;
                        }
                        via.push(point(p)?)
                    }
                }
            }
        } else {
            let mut next = j.get("via");
            while let Some(v) = next {
                if via.len() >= 3 {
                    return None;
                }
                via.push(point(v)?);
                next = v.get("next");
            }
        }
        Some(Identity {
            from: self.end(&j["from"])?,
            to: self.end(&j["to"])?,
            via,
            rides: Some(j["rides"].as_str()?.to_owned()),
        })
    }

    fn row(self, e: &Value) -> Option<Row> {
        let j = &e["j"];
        if super::private_start(j["from"]["title"].as_str()?)
            || j["at"].as_u64()? > 4_102_444_800
            || (self == Self::Ios && !j["arriveBy"].is_boolean())
            || (self != Self::Ios && !matches!(j["mode"].as_str(), Some("dep" | "arr")))
            || (self != Self::Android && j["description"].as_str()?.is_empty())
            || (self == Self::Android && !valid_names(j["rides"].as_str()?))
        {
            return None;
        }
        let row = Row {
            id: e["id"].as_str()?.to_owned(),
            trip: self.identity(j)?,
            dep: e["dep"].as_i64()?,
            arr: e["arr"].as_i64()?,
            t: e["t"].as_i64()?,
        };
        row.valid().then_some(row)
    }
}

// Standalone Android departure records also support journeys made entirely on foot.
fn valid_names(names: &str) -> bool {
    names.is_empty()
        || names.split(' ').all(|name| {
            let mut fields = name.split('|');
            let station = |s: Option<&str>| s.is_some_and(|s| s.starts_with("st:") && s.len() > 3);
            station(fields.next())
                && fields.next().is_some_and(|n| (1..=10).contains(&n.len()) && n.bytes().all(|b| b.is_ascii_digit()))
                && station(fields.next())
                && fields.next().is_some()
                && fields.next().is_none()
        })
}
pub(super) fn decode(trip: Value) -> Option<Value> {
    let id = Format::Android.identity(&trip)?;
    (id.valid()
        && valid_names(id.rides.as_deref()?)
        && matches!(trip["mode"].as_str(), Some("dep" | "arr"))
        && trip["at"].as_u64()? <= 4_102_444_800)
        .then_some(trip)
}

#[derive(Deserialize)]
pub struct Book {
    format: Format,
    raw: Option<String>,
    now: Option<f64>,
    wall: Option<f64>,
    #[serde(flatten)]
    edit: Edit,
}
#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "camelCase")]
enum Edit {
    Read,
    List,
    Cleanup,
    Find { trip: Value },
    Insert { item: Value },
    Restore { item: Value },
    Extend { id: String, arr: i64 },
    Renew { trip: Value, replacement: Value, dep: i64, arr: i64, plan: Option<Value> },
    Update { before: Value, item: Value },
    Remove { id: String },
}

fn rows(format: Format, items: &[Value]) -> (Vec<usize>, Vec<Row>) {
    items.iter().enumerate().filter_map(|(i, e)| Some((i, format.row(e)?))).unzip()
}

impl Book {
    pub(super) fn reading(&self) -> bool {
        matches!(self.edit, Edit::Read)
    }
    pub(super) fn answer(self) -> Option<Value> {
        let Self { format, raw, now, wall, edit } = self;
        let mut disk = match raw {
            None => vec![],
            Some(s) => {
                let file: File = serde_json::from_str(&s).ok()?;
                if file.v != 1 {
                    return None;
                }
                file.items
            }
        };
        let read = matches!(edit, Edit::Read);
        let list = matches!(edit, Edit::List);
        let (source, good) = rows(format, &disk);
        let (mut changed, mut status, mut selected) = (false, "ok", None);
        let display = |records: &[Row]| super::visible(records, now);
        let mut visible = display(&good);
        match edit {
            Edit::Read | Edit::List => {}
            Edit::Find { trip } => {
                let trip = format.identity(&trip)?;
                selected = visible.iter().copied().find(|&i| good[i].trip.same(&trip)).map(|i| source[i]);
            }
            Edit::Cleanup => {
                let cutoff = now?.min(wall?) - 86400.;
                for (&i, row) in source.iter().zip(&good).rev() {
                    if row.expired(Some(cutoff)) {
                        disk.remove(i);
                        changed = true
                    }
                }
            }
            Edit::Insert { ref item } | Edit::Restore { ref item } => {
                let row = format.row(item)?;
                // An undo is idempotent for the same trip, never for a colliding identifier.
                let duplicate = visible.iter().copied().find(|&i| good[i].trip.same(&row.trip));
                if row.expired(now) {
                    status = "over"
                } else if let Some(i) = duplicate {
                    status = if matches!(edit, Edit::Restore { .. }) { "present" } else { "duplicate" };
                    selected = Some(source[i]);
                } else if disk.iter().any(|r| r["id"] == row.id) {
                    status = "collision"
                } else if visible.len() >= super::LIMIT {
                    status = "full"
                } else {
                    selected = Some(disk.len());
                    disk.push(item.clone());
                    changed = true;
                }
            }
            Edit::Extend { id, arr } => {
                if let Some(i) = visible.iter().copied().find(|&i| good[i].id == id) {
                    selected = Some(source[i]);
                    if arr > good[i].arr && arr <= i64::from(u32::MAX) {
                        disk[source[i]]["arr"] = json!(arr);
                        changed = true;
                    }
                }
            }
            Edit::Renew { trip, replacement, dep, arr, plan } => {
                let trip = format.identity(&trip)?;
                let i = visible.iter().copied().find(|&i| good[i].trip.same(&trip))?;
                let mut next = json!({"id":good[i].id,"t":good[i].t,"j":replacement,"dep":dep,"arr":arr});
                if let Some(p) = plan {
                    next["plan"] = p
                }
                let row = format.row(&next)?;
                if row.expired(now) || good.iter().enumerate().any(|(k, r)| k != i && r.trip.same(&row.trip)) {
                    return None;
                }
                disk[source[i]] = next;
                selected = Some(source[i]);
                changed = true;
            }
            Edit::Update { before, mut item } => {
                let old = format.row(&before)?;
                let i = visible.iter().copied().find(|&i| good[i].id == old.id)?;
                let actual = &disk[source[i]];
                // Reject out-of-order refreshes, including a second reply for a replaced snapshot.
                if *actual != before
                    || item["j"] != before["j"]
                    || item["dep"] != before["dep"]
                    || item["id"] != before["id"]
                    || item["t"] != before["t"]
                {
                    return None;
                }
                item["arr"] = json!(old.arr.max(item["arr"].as_i64()?));
                let _ = format.row(&item)?;
                changed = item != before;
                disk[source[i]] = item;
                selected = Some(source[i]);
            }
            Edit::Remove { id } => {
                // A duplicate must not reappear after the original is removed.
                if let Some(i) = visible.iter().copied().find(|&i| good[i].id == id) {
                    for (&p, r) in source.iter().zip(&good).rev() {
                        if r.id == id || r.trip.same(&good[i].trip) {
                            disk.remove(p);
                            changed = true
                        }
                    }
                }
            }
        }
        let selected = selected.map(|p| &disk[p]);
        let (source, good) = if changed { rows(format, &disk) } else { (source, good) };
        if changed {
            visible = display(&good)
        }
        let items = if format == Format::Ios && !list {
            Vec::new()
        } else {
            visible.iter().map(|&i| &disk[source[i]]).collect::<Vec<_>>()
        };
        let mut out = json!({"changed":changed,"status":status,"selected":selected,"empty":disk.is_empty(),
            "items":items,
            "ids":disk.iter().filter_map(|v|v["id"].as_str()).collect::<Vec<_>>()});
        if format == Format::Ios {
            out["records"] =
                if read || changed { json!(source.iter().map(|&i| &disk[i]).collect::<Vec<_>>()) } else { json!([]) };
        }
        if changed {
            out["raw"] = Value::String(serde_json::to_string(&json!({"v":1,"items":disk})).ok()?);
        }
        Some(out)
    }
}
