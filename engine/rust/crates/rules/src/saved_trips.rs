//! Saved journeys. One set of rules owns bookmark identity, admission, expiry,
//! updates and restoration. A bookmark survives a missing local snapshot.
mod book;
mod snapshot;
use kante_share::{End, Via};
use serde::Deserialize;
use serde_json::{json, Value};

pub(super) const LIMIT: usize = 20;
pub(super) const GRACE: f64 = 7200.0;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    Same(Box<[Identity; 2]>),
    Over { arr: f64, now: f64 },
    Book(book::Book),
    Decode(Value),
    Draft(Draft),
    Layout(snapshot::Layout),
    Snapshot(snapshot::Snapshot),
}

#[derive(Clone, Deserialize)]
pub struct Identity {
    rides: Option<String>,
    from: End,
    to: End,
    #[serde(default)]
    via: Vec<Via>,
}

fn near(a: &End, b: &End) -> bool {
    a.lat.zip(b.lat).is_some_and(|(x, y)| (x - y).abs() < 1e-4)
        && a.lon.zip(b.lon).is_some_and(|(x, y)| (x - y).abs() < 1e-4)
}

fn station(end: &End) -> Option<&str> {
    end.id.as_deref().filter(|id| id.starts_with("st:"))
}

impl Identity {
    fn same(&self, other: &Self) -> bool {
        self.rides == other.rides
            && (near(&self.from, &other.from) || station(&self.from).is_some_and(|id| Some(id) == station(&other.from)))
            && near(&self.to, &other.to)
            && self.via.len() == other.via.len()
            && self.via.iter().zip(&other.via).all(|(a, b)| {
                a.stay == b.stay
                    && match (station(&a.end), station(&b.end)) {
                        (None, None) => near(&a.end, &b.end),
                        (left, right) => left == right,
                    }
            })
    }

    fn valid(&self) -> bool {
        fn positioned(end: &End) -> bool {
            end.lat.is_some_and(|v| v.abs() <= 90.0) && end.lon.is_some_and(|v| v.abs() <= 180.0)
        }
        positioned(&self.from)
            && positioned(&self.to)
            && self.via.len() <= 3
            && self.via.iter().all(|v| positioned(&v.end))
            && self.via.iter().map(|v| u64::from(v.stay)).sum::<u64>() <= 43_200
    }
}

#[derive(Clone, Deserialize)]
struct Row {
    id: String,
    trip: Identity,
    dep: i64,
    arr: i64,
    t: i64,
}

impl Row {
    fn valid(&self) -> bool {
        !self.id.is_empty()
            && self.id.chars().count() <= 40
            && self.dep > 0
            && self.dep <= self.arr
            && self.arr <= i64::from(u32::MAX)
            && (1..8_640_000_000_000_000).contains(&self.t)
            && self.trip.rides.as_deref().is_some_and(|s| !s.is_empty() && s.split(' ').all(|r| r.starts_with("st:")))
            && self.trip.valid()
    }
    fn expired(&self, now: Option<f64>) -> bool {
        now.is_some_and(|s| self.arr as f64 + GRACE <= s)
    }
}

fn visible(items: &[Row], now: Option<f64>) -> Vec<usize> {
    let mut kept: Vec<usize> = Vec::new();
    for (i, row) in items.iter().enumerate() {
        if !row.expired(now) && !kept.iter().any(|&j| items[j].id == row.id || items[j].trip.same(&row.trip)) {
            kept.push(i);
        }
    }
    kept.sort_by_key(|&i| (items[i].dep, items[i].t));
    kept.truncate(LIMIT);
    kept
}

/// A saved journey from a live fix must start at a public stop, even if we
/// cannot identify one. In that case there is no safe bookmark to write.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Draft {
    start_title: String,
    at: u32,
    arrive_by: bool,
    dep: u32,
    arr: u32,
    board: Option<Board>,
}
#[derive(Deserialize)]
struct Board {
    dep: u32,
    planned: Option<u32>,
    lat: f64,
    lon: f64,
    title: String,
}
fn private_start(title: &str) -> bool {
    matches!(title, "Your location" | "My location" | "Map centre")
}

impl Draft {
    fn decide(self) -> Option<Value> {
        let mut at = self.at;
        let mut dep = self.dep;
        let private_start = private_start(&self.start_title);
        if private_start {
            let board = self.board?;
            if board.lat.abs() > 90. || board.lon.abs() > 180. || board.title.trim().is_empty() {
                return None;
            }
            dep = board.dep;
            if !self.arrive_by {
                at = board.planned.unwrap_or(dep).checked_sub(60)?
            }
        }
        (dep > 0 && self.arr >= dep).then(|| json!({"at":at,"dep":dep,"arr":self.arr,"station":private_start}))
    }
}

impl Question {
    pub fn answer(self) -> Value {
        match self {
            Self::Same(pair) => json!(pair[0].same(&pair[1])),
            Self::Over { arr, now } => json!(arr + GRACE <= now),
            Self::Book(book) => {
                let reading = book.reading();
                book.answer().unwrap_or_else(|| {
                    if reading {
                        json!({"changed":false,"status":"damaged","empty":false,"items":[],"records":[],"ids":[]})
                    } else {
                        Value::Null
                    }
                })
            }
            Self::Decode(trip) => book::decode(trip).unwrap_or(Value::Null),
            Self::Draft(draft) => draft.decide().unwrap_or(Value::Null),
            Self::Layout(layout) => layout.answer().unwrap_or(Value::Null),
            Self::Snapshot(snapshot) => snapshot.answer().unwrap_or(Value::Null),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn trip(n: usize) -> Value {
        json!({"rides":format!("st:{n}|11"),"from":{"id":"st:a","lat":46.0,"lon":7.0},
            "to":{"id":"st:b","lat":47.0,"lon":8.0}})
    }

    fn ask(q: Value) -> Value {
        let wire = crate::answer(&json!({"saved-trips":q}).to_string());
        let response = serde_json::from_str::<Value>(&wire).unwrap();
        assert!(response["wrong"].is_null(), "{wire}");
        response["is"].clone()
    }

    #[test]
    fn same_station_is_enough_at_the_start_but_the_destination_must_be_near() {
        let a = trip(1);
        let mut b = a.clone();
        b["from"]["lat"] = json!(46.5);
        assert_eq!(ask(json!({"same":[a,b]})), true);
        b["to"]["lat"] = json!(47.5);
        assert_eq!(ask(json!({"same":[a,b]})), false);
        b["to"]["lat"] = json!(47.00003);
        b["from"] = json!({"lat":46.00003,"lon":7.0});
        assert_eq!(ask(json!({"same":[a,b]})), true);
    }

    #[test]
    fn vias_are_ordered_and_a_pin_is_distinct_from_its_station() {
        let mut a = trip(1);
        a["via"] = json!([{"id":"st:z","lat":46.0,"lon":7.0,"stay":60},{"lat":45.0,"lon":7.0,"stay":90}]);
        let mut b = a.clone();
        b["via"][0]["lat"] = json!(46.1);
        assert_eq!(ask(json!({"same":[a,b]})), true);
        b["via"][1]["stay"] = json!(60);
        assert_eq!(ask(json!({"same":[a,b]})), false);
        b = a.clone();
        b["via"][0]["id"] = Value::Null;
        assert_eq!(ask(json!({"same":[a,b]})), false);
        b = a.clone();
        b["via"].as_array_mut().unwrap().reverse();
        assert_eq!(ask(json!({"same":[a,b]})), false);
    }

    #[test]
    fn private_bookmarks_use_only_the_boarding_stop_and_its_planned_time() {
        let mut d = json!({"startTitle":"Your location","arriveBy":false,"at":80,"dep":100,"arr":555});
        assert!(ask(json!({"draft":d})).is_null());
        d["board"] = json!({"lat":47.,"lon":8.,"title":"Bern","dep":200,"planned":180});
        assert_eq!(ask(json!({"draft":d})), json!({"dep":200,"arr":555,"at":120,"station":true}));
        d["arriveBy"] = json!(true);
        assert_eq!(ask(json!({"draft":d}))["at"], 80);
        d["startTitle"] = json!("Bern");
        assert_eq!(ask(json!({"draft":d}))["dep"], 100);
    }
}

#[cfg(test)]
mod persistence {
    use super::*;

    fn ask(q: Value) -> Value {
        let wire = crate::answer(&json!({"saved-trips":q}).to_string());
        let response = serde_json::from_str::<Value>(&wire).unwrap();
        assert!(response["wrong"].is_null(), "{wire}");
        response["is"].clone()
    }

    fn row(format: &str, n: usize, dep: u32) -> Value {
        let mut j = json!({"at":dep,"rides":format!("st:a|{n}|st:b|IC"),"description":"IC 1"});
        if format == "ios" {
            j["from"] = json!({"title":"Bern","latitude":46.9,"longitude":7.4,"kanteID":"st:a"});
            j["to"] = json!({"title":"Olten","latitude":47.3,"longitude":7.9,"kanteID":"st:b"});
            j["arriveBy"] = json!(false);
        } else {
            j["from"] = json!({"title":"Bern","lngLat":[7.4,46.9],"kanteId":"st:a"});
            j["to"] = json!({"title":"Olten","lngLat":[7.9,47.3],"kanteId":"st:b"});
            j["mode"] = json!("dep");
        }
        json!({"id":n.to_string(),"dep":dep,"arr":dep+60,"j":j,"t":1000+n})
    }

    fn edit(format: &str, items: Value, now: u32, mut action: Value) -> Value {
        action["format"] = json!(format);
        action["now"] = json!(now);
        action["raw"] = Value::String(json!({"v":1,"items":items}).to_string());
        ask(json!({"book":action}))
    }
    fn disk(answer: &Value) -> Value {
        serde_json::from_str::<Value>(answer["raw"].as_str().unwrap()).unwrap()["items"].clone()
    }

    #[test]
    fn host_formats_have_identical_order_admission_time_and_undo() {
        for f in ["web", "ios", "android"] {
            let a = row(f, 1, 200);
            let b = row(f, 2, 100);
            let raw = json!([a, b, b]);
            let list = edit(f, raw.clone(), 100, json!({"op":"list"}));
            assert_eq!(list["items"], json!([b, a]));
            let duplicate = edit(f, raw.clone(), 100, json!({"op":"insert","item":b}));
            assert_eq!(duplicate["status"], "duplicate");
            assert!(duplicate["raw"].is_null());
            let removed = edit(f, raw.clone(), 100, json!({"op":"remove","id":"2"}));
            assert_eq!(disk(&removed), json!([a]));
            let restored = edit(f, disk(&removed), 100, json!({"op":"restore","item":b}));
            assert_eq!(disk(&restored), json!([a, b]));
            assert_eq!(edit(f, disk(&restored), 100, json!({"op":"restore","item":b}))["status"], "present");
            assert_eq!(edit(f, disk(&restored), 7360, json!({"op":"list"}))["items"], json!([a]));
            assert_eq!(edit(f, json!([a]), 7360, json!({"op":"restore","item":b}))["status"], "over");
            let mut conflict = b.clone();
            conflict["id"] = json!("1");
            assert_eq!(edit(f, json!([a]), 100, json!({"op":"restore","item":conflict}))["status"], "collision");
            let full = (1..=20).map(|i| row(f, i, 500)).collect::<Vec<_>>();
            assert_eq!(edit(f, json!(full), 100, json!({"op":"insert","item":row(f,21,100)}))["status"], "full");
        }
    }

    #[test]
    fn unsupported_files_do_not_allow_writes_and_unknown_rows_are_preserved() {
        for raw in ["", "{", r#"{"v":2,"items":[]}"#, r#"{"v":1,"items":{}}"#, r#"{"v":1,"items":[],"extra":1}"#] {
            let mut q = json!({"format":"web","op":"insert","raw":raw,"now":100,"item":row("web",1,100)});
            assert!(ask(json!({"book":q})).is_null());
            q["op"] = json!("read");
            assert_eq!(ask(json!({"book":q}))["status"], "damaged");
        }
        let early = row("web", 1, 100);
        let late = row("web", 2, 180000);
        let raw = json!([early,{"id":"bad","x":1},late]);
        let edited = edit("web", raw.clone(), 172800, json!({"op":"extend","id":"2","arr":181000}));
        assert_eq!(disk(&edited)[0], early);
        assert_eq!(disk(&edited)[1], raw[1]);
        assert_eq!(disk(&edited)[2]["arr"], 181000);
        assert_eq!(edit("web", raw.clone(), 172800, json!({"op":"cleanup","wall":100}))["changed"], false);
        assert_eq!(edit("web", raw.clone(), 100, json!({"op":"cleanup","wall":172800}))["changed"], false);
        let cleaned = edit("web", raw.clone(), 172800, json!({"op":"cleanup","wall":172800}));
        assert_eq!(disk(&cleaned), json!([raw[1], late]));
        assert_eq!(cleaned["ids"], json!(["bad", "2"]));
        let removed = edit("web", raw.clone(), 172800, json!({"op":"remove","id":"2"}));
        assert_eq!(disk(&removed), json!([early, raw[1]]));
    }

    #[test]
    fn update_owns_only_the_original_record_and_never_shortens_it() {
        let mut old = row("web", 1, 100);
        old["snapshot"] = json!("old");
        let mut new = old.clone();
        new["arr"] = json!(150);
        new["snapshot"] = json!("new");
        let action = json!({"op":"update","before":old,"item":new});
        let reply = edit("web", json!([old]), 100, action.clone());
        assert_eq!(reply["selected"]["arr"], 160);
        assert_eq!(reply["selected"]["snapshot"], "new");
        for items in [json!([]), disk(&reply), json!([row("web", 2, 100)])] {
            assert!(edit("web", items, 100, action.clone()).is_null())
        }
        let next = row("web", 2, 200);
        let renew = json!({"op":"renew","trip":old["j"],"replacement":next["j"],"dep":200,"arr":260});
        let changed = edit("web", json!([old]), 100, renew.clone());
        assert_eq!(changed["selected"]["id"], old["id"]);
        assert_eq!(changed["selected"]["t"], old["t"]);
        assert!(changed["selected"]["snapshot"].is_null());
        assert!(edit("web", json!([old, next]), 100, renew).is_null());
    }

    #[test]
    fn only_matching_card_layouts_resume_and_private_plans_drop_access_geometry() {
        let mut q = json!({"legs":[null,["IC","20261230"],null,["S","20261230"]],
            "held":[false,true,false,true],"ranges":[[1,1],[3,3]],"savedDep":200,"dep":100,"boarding":200});
        let compact = ask(json!({"layout":q}));
        assert_eq!(compact["skip"], 0);
        assert_eq!(compact["flags"], 2);
        q["flags"] = json!(3);
        q["full"] = json!(true);
        let full = ask(json!({"layout":q}));
        assert_eq!(full["skip"], 1);
        assert_eq!(full["ranges"], json!([[0, 0], [2, 2]]));
        assert_eq!(full["live"], true);
        for (k, bad) in [
            ("identity", json!(["old", "new"])),
            ("ranges", json!([[0, 1]])),
            ("ranges", json!([[1, 5]])),
            ("held", json!([true, false, false, true])),
            ("flags", json!(4)),
        ] {
            let mut wrong = q.clone();
            wrong[k] = bad;
            assert!(ask(json!({"layout":wrong})).is_null());
        }
    }

    #[test]
    fn projection_removes_position_and_unrelated_calls_and_suppresses_unchanged_writes() {
        let mut plan = json!({"dep":100,"arr":200,"station":true,"legs":[
            {"kind":{"case":"walk","value":{"dep":100,"from":{"lat":47.0},"geometry":"private"}}},
            {"kind":{"case":"ride","value":{"tripId":"IC","serviceDate":"20261230","line":{"name":"IC","geometry":"private"},
                "from":{"seq":1,"dep":120,"quay":{"stationName":"Bern","pos":"private"}},"to":{"seq":3,"arr":200},
                "known":{"at":100,"trip":{"calls":[{"seq":1,"dep":125},{"seq":2,"quay":{"stationName":"private"}},{"seq":3,"arr":204}]}}}}}]});
        let snapshot = ask(json!({"snapshot":{"write":{"plan":plan}}}));
        assert!(!snapshot.as_str().unwrap().contains("private"));
        let restored = ask(json!({"snapshot":{"read":snapshot}}));
        assert_eq!(restored["legs"][1]["kind"]["value"]["known"]["trip"]["calls"].as_array().unwrap().len(), 2);
        plan["legs"][1]["kind"]["value"]["known"]["at"] = json!(101);
        assert_eq!(ask(json!({"snapshot":{"write":{"plan":plan,"previous":snapshot}}})), snapshot);
        plan["legs"][1]["kind"]["value"]["tripId"] = json!("");
        assert!(ask(json!({"snapshot":{"read":plan.to_string()}})).is_null());
        assert!(ask(json!({"snapshot":{"read":"bad"}})).is_null());
    }
}
