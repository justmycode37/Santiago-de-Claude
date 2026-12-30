//! Station boards. Times are Unix seconds unless marked ms. Return indices so the
//! original protobuf rows, formatting and actions can stay with their caller.
mod flow;
pub(crate) mod snapshot;
use crate::geo::{dist_m, Place};
use kante_ways::identity::{platform_changed, platform_key};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap, HashSet};

const FEW: usize = 6;
const LIMIT: usize = 200;
const REFRESH_MS: f64 = 30_000.0;
const RECENT_MS: f64 = 60_000.0;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum Question {
    Flow(flow::Flow),
    Snapshot(snapshot::Snapshot),
    Kept {
        times: Vec<f64>,
        at: f64,
        now: f64,
    },
    Delay([u32; 2]),
    Hint {
        hint: String,
        quays: Vec<HintQuay>,
    },
    Edges {
        points: Vec<Point>,
        quays: Vec<Quay>,
    },
    Order {
        rows: Vec<Departure>,
        selected: Option<Vec<String>>,
        now: Option<f64>,
        #[serde(default)]
        all: bool,
    },
    Mark {
        rows: Vec<Departure>,
        state: Option<Memory>,
        now: Option<f64>,
        #[serde(default)]
        live: bool,
    },
    List {
        rows: Vec<Row>,
        now: f64,
        edge: Option<Edge>,
        limit: Option<usize>,
        #[serde(default)]
        wheelchair: bool,
    },
    Services {
        rows: Vec<Service>,
        now: f64,
    },
    Nearby {
        age: Option<f64>,
        every: f64,
        kept: bool,
        failed: bool,
        count: usize,
    },
    Platforms {
        keys: Vec<String>,
    },
    Refresh {
        age_ms: Option<f64>,
        ttl_ms: Option<f64>,
        #[serde(default)]
        hidden: bool,
        #[serde(default)]
        background: bool,
        #[serde(default)]
        pending: bool,
    },
    Tick {
        times: Vec<u32>,
        limit: usize,
        now: i64,
        age_ms: Option<i64>,
    },
    Sections {
        now: Clock,
        rows: Vec<Clock>,
    },
    Page(Page),
}

impl Question {
    pub fn answer(self) -> Value {
        match self {
            Self::Flow(q) => q.answer(),
            Self::Snapshot(q) => q.answer(),
            Self::Kept { times, at, now } => snapshot::nearby(times, at, now),
            Self::Delay([dep, aimed]) => json!(snapshot::delay(dep, aimed)),
            Self::Hint { hint, quays } => json!(platform_hint(hint.trim(), &quays)),
            Self::Edges { points, quays } => edges(&points, &quays),
            Self::Order { rows, selected, now, all } => order(&rows, selected, now, all),
            Self::Mark { rows, state, now, live } => state.unwrap_or_default().mark(rows, now, live),
            Self::List { rows, now, edge, limit, wheelchair } => list(&rows, now, edge, limit, wheelchair),
            Self::Services { rows, now } => services(&rows, now),
            Self::Nearby { age, every, kept, failed, count } => {
                // An exhausted old board says nothing about what leaves now.
                let old = failed || kept || age.is_none_or(|s| s.abs() > every + 30.);
                let kind = if count > 0 {
                    "departures"
                } else if !old {
                    "none"
                } else if failed {
                    "unavailable"
                } else {
                    "loading"
                };
                json!({"old":old,"kind":kind})
            }
            Self::Platforms { keys } => platforms(keys),
            Self::Refresh { age_ms, ttl_ms, hidden, background, pending } => {
                let age = age_ms.map(f64::abs);
                json!({
                    "asks": !hidden && !background, "everyMs": REFRESH_MS as u32,
                    "recent": age.is_some_and(|a| a < ttl_ms.unwrap_or(RECENT_MS)),
                    "stale": age.is_some_and(|a| a > RECENT_MS),
                    "reconnect": pending || age.is_some_and(|a| a >= REFRESH_MS),
                    "few": FEW, "limit": LIMIT, "recentMs": RECENT_MS as u32,
                })
            }
            Self::Tick { times, limit, now, age_ms } => {
                let stale = age_ms.map(|age| (RECENT_MS as i64 + 1).saturating_sub(age)).filter(|&ms| ms > 0);
                let flips = times
                    .into_iter()
                    .map(|t| i64::from(t).saturating_sub(now))
                    .filter(|&left| left >= 0)
                    .take(limit)
                    .map(|left| (left % 60 + 1) * 1000);
                json!(flips.chain(stale).min().map(|ms| ms.clamp(1000, 60_000)))
            }
            Self::Sections { now, rows } => sections(now, rows),
            Self::Page(page) => page.merge(),
        }
    }
}

#[derive(Deserialize)]
pub struct HintQuay {
    id: String,
    sloid: String,
    label: String,
}

// A deep link can name a quay or a sign. Wait for the quays before
// interpreting an identifier as a sign.
fn platform_hint(hint: &str, quays: &[HintQuay]) -> Option<String> {
    if hint.is_empty() {
        return None;
    }
    if let Some(q) = quays.iter().find(|q| q.id == hint || q.sloid == hint) {
        let key = platform_key(&q.label);
        return (!key.is_empty()).then_some(key);
    }
    if hint.contains(':') {
        return None;
    }
    let key = platform_key(hint);
    (!key.is_empty() && (quays.is_empty() || quays.iter().any(|q| platform_key(&q.label) == key))).then_some(key)
}

#[derive(Deserialize)]
pub struct Point {
    key: String,
    at: Place,
}

#[derive(Deserialize)]
pub struct Quay {
    id: String,
    key: String,
    at: Place,
    exact: bool,
    station: bool,
}

fn edges(points: &[Point], quays: &[Quay]) -> Value {
    let mut out = BTreeMap::new();
    let mut named = BTreeMap::<_, Vec<_>>::new();
    for q in quays {
        if q.station {
            out.insert(&q.id, vec![]);
        } else if !q.key.is_empty() && points.iter().any(|p| p.key == q.key) {
            named.entry(&q.key).or_default().push(q);
        } else {
            let mut near: Vec<_> = points
                .iter()
                .enumerate()
                .filter(|(_, p)| q.exact && p.key.is_empty())
                .map(|(i, p)| (i, dist_m(p.at, q.at)))
                .collect();
            near.sort_by(|a, b| a.1.total_cmp(&b.1));
            let limit = near.first().map_or(0., |p| (p.1 + 1.5).min(9.));
            out.insert(&q.id, near.into_iter().filter(|p| p.1 <= limit).map(|p| p.0).collect());
        }
    }
    // Two sides of a road can have the same letter. Only split when every
    // quay has a precise position and a matching point within 25 m.
    for (key, group) in named {
        let same: Vec<_> = points.iter().enumerate().filter(|(_, p)| p.key == *key).map(|(i, _)| i).collect();
        let closest = |pool: &[usize], at| {
            pool.iter().copied().min_by(|&a, &b| dist_m(points[a].at, at).total_cmp(&dist_m(points[b].at, at))).unwrap()
        };
        let homes: Vec<_> = group.iter().map(|q| closest(&same, q.at)).collect();
        let split =
            same.len() > 1 && group.iter().zip(&homes).all(|(q, &i)| q.exact && dist_m(points[i].at, q.at) <= 25.);
        let served: Vec<_> = same.iter().copied().filter(|i| homes.contains(i)).collect();
        for (q, home) in group.into_iter().zip(homes) {
            let assigned = same
                .iter()
                .copied()
                .filter(|&i| !split || (if served.contains(&i) { i } else { closest(&served, points[i].at) }) == home);
            out.insert(&q.id, assigned.collect());
        }
    }
    json!(out)
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Departure {
    // trip|service date|sequence, absent when the engine gave no trip id.
    id: Option<String>,
    dep: u32,
    #[serde(default)]
    cancelled: bool,
    #[serde(default)]
    quay: String,
    top_up: Option<String>,
}

// The primary answer can contain repeated calls. Keep those on the regular
// board. Never add a duplicate from a top-up, or a call moved to another quay.
fn order(rows: &[Departure], selected: Option<Vec<String>>, now: Option<f64>, all: bool) -> Value {
    let own = |q: &String| selected.as_ref().is_some_and(|ids| ids.contains(q));
    let enough = rows.iter().filter(|r| r.top_up.is_none() && !r.cancelled && own(&r.quay)).take(FEW).count() == FEW;
    let mut seen = HashSet::new();
    let mut indices = Vec::new();
    for (i, row) in rows.iter().enumerate() {
        if let Some(q) = &row.top_up {
            if q != &row.quay || (!all && (enough || !own(q))) || now.is_some_and(|t| row.dep as f64 > t + 86400.) {
                continue;
            }
        }
        if row.id.as_ref().is_some_and(|id| !seen.insert(id)) && (all || row.top_up.is_some()) {
            continue;
        }
        indices.push(i);
    }
    indices.sort_by_key(|&i| rows[i].dep);
    json!(indices)
}

#[derive(Default, Deserialize, Serialize)]
pub struct Memory {
    known: BTreeMap<String, u32>,
    heard: bool,
}

impl Memory {
    // No clock means learning a saved answer. It never supersedes live data
    // heard in this session. A timetable-only reply cannot reinstate a trip.
    fn mark(mut self, rows: Vec<Departure>, now: Option<f64>, live: bool) -> Value {
        let mut marked = vec![];
        if let Some(t) = now {
            self.known.retain(|_, dep| *dep as f64 + 60. >= t);
            self.heard |= live;
        }
        if now.is_some() || !self.heard {
            for (i, row) in rows.into_iter().enumerate() {
                let Some(id) = row.id.filter(|s| !s.is_empty()) else { continue };
                if row.cancelled {
                    self.known.insert(id, row.dep);
                } else if now.is_some() && live {
                    self.known.remove(&id);
                } else if now.is_some() && self.known.contains_key(&id) {
                    marked.push(i);
                }
            }
        }
        json!({"state":self, "marked":marked})
    }
}

#[derive(Deserialize)]
pub struct Edge {
    key: String,
    #[serde(default)]
    points: Vec<usize>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Row {
    dep: u32,
    #[serde(default)]
    id: String,
    #[serde(default, alias = "key")]
    label: String,
    planned: Option<String>,
    #[serde(default)]
    edges: Vec<usize>,
    #[serde(default)]
    step_free: bool,
}

fn list(rows: &[Row], now: f64, edge: Option<Edge>, limit: Option<usize>, wheelchair: bool) -> Value {
    let mut active = 0;
    let mut pool = Vec::new();
    let mut here = Vec::new();
    for (i, r) in rows.iter().enumerate() {
        if (r.dep as f64) < now {
            continue;
        }
        active += 1;
        if wheelchair && !r.step_free {
            continue;
        }
        pool.push(i);
        if let Some(e) = &edge {
            let key = platform_key(&r.label);
            if r.edges.iter().any(|pt| e.points.contains(pt))
                || (!e.key.is_empty()
                    && ((r.edges.is_empty() && key == e.key)
                        || (r.planned.as_ref().is_some_and(|p| platform_key(p) == e.key) && key != e.key)))
            {
                here.push(i);
            }
        }
    }
    let others = edge.is_some() && here.is_empty() && !pool.is_empty();
    if !here.is_empty() {
        pool = here;
    }
    pool.sort_by_key(|&i| rows[i].dep);
    let count = pool.len();
    let mut seen = HashMap::<_, usize>::new();
    let visible: Vec<_> = pool
        .into_iter()
        .take(limit.unwrap_or(count))
        .map(|i| {
            let r = &rows[i];
            let changed = r.planned.as_ref().is_some_and(|p| platform_changed(p, &r.label));
            let show = others || changed || edge.as_ref().is_none_or(|e| e.key != platform_key(&r.label));
            let n = seen.entry(&r.id).or_default();
            let item = json!({"index":i, "repeat": *n, "show":show, "changed":changed});
            *n += 1;
            item
        })
        .collect();
    json!({"rows":visible, "active":active, "others":others, "more":count > visible.len()})
}

#[derive(Deserialize)]
pub struct Service {
    dep: f64,
    category: String,
    number: String,
    headsign: String,
    #[serde(default)]
    towards: String,
    #[serde(default)]
    cancelled: bool,
}

fn services(rows: &[Service], now: f64) -> Value {
    let mut coming: Vec<_> = rows.iter().enumerate().filter(|(_, r)| r.dep >= now).collect();
    coming.sort_by(|a, b| a.1.dep.total_cmp(&b.1.dep));
    let mut seen = HashSet::new();
    let result: Vec<_> = coming
        .into_iter()
        .filter_map(|(i, r)| {
            let to = if r.headsign.is_empty() { &r.towards } else { &r.headsign };
            let key = (&r.category, &r.number, to, r.cancelled);
            seen.insert(key).then(|| json!({"index":i, "key":key}))
        })
        .take(4)
        .collect();
    json!(result)
}

fn platforms(keys: Vec<String>) -> Value {
    let groups = kante_ways::identity::platform_groups(&keys);
    json!(groups.into_iter().map(|(key, indices)| json!({"key":key,"indices":indices})).collect::<Vec<_>>())
}

// The adapter supplies Swiss calendar boundaries. The start of an hour as
// an instant distinguishes the two 02:00 blocks on a fall-back day.
#[derive(Deserialize)]
pub struct Clock {
    dep: i64,
    day: i64,
    hour: i64,
}

fn sections(now: Clock, rows: Vec<Clock>) -> Value {
    let mut near = now.hour;
    let mut groups: Vec<(&str, i64, usize, usize)> = Vec::new();
    for (i, r) in rows.into_iter().enumerate() {
        let delta = r.dep.saturating_sub(now.dep);
        let (kind, key) = if r.day > now.day {
            ("NEXT_DAY", r.day)
        } else if delta < 3600 || r.hour <= near {
            near = near.max(r.hour);
            if delta < 300 {
                ("IMMINENT", 0)
            } else {
                ("UPCOMING", 0)
            }
        } else {
            ("HOUR_BLOCK", r.hour)
        };
        if let Some(g) = groups.last_mut().filter(|g| g.0 == kind && g.1 == key) {
            g.3 += 1;
        } else {
            groups.push((kind, key, i, i + 1));
        }
    }
    let imminent = groups.iter().any(|g| g.0 == "IMMINENT");
    let same_day = groups.iter().filter(|g| g.0 != "NEXT_DAY").count();
    json!(groups
        .iter()
        .map(|&(kind, key, start, end)| {
            let title = match kind {
                "NEXT_DAY" if key == now.day.saturating_add(1) => "tomorrow",
                "NEXT_DAY" => "date",
                _ if groups.len() == 1 => "",
                "IMMINENT" => "now",
                "HOUR_BLOCK" => "hour",
                "UPCOMING" if imminent => "later",
                "UPCOMING" if same_day == 1 => "today",
                _ => "",
            };
            json!({"kind":kind,"key":format!("{kind}:{key}"),"title":title,"start":start,"end":end})
        })
        .collect::<Vec<_>>())
}

#[derive(Deserialize)]
struct Call {
    id: String,
    dep: u32,
    #[serde(default)]
    tail: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Page {
    current: Vec<Call>,
    incoming: Vec<Call>,
    count: usize,
    now: f64,
    later: bool,
    more: Option<bool>,
    #[serde(default)]
    primary_started: bool,
    #[serde(default)]
    primary_answered: bool,
}

// Indices refer to current + incoming. A silent refresh replaces the primary
// answer but keeps the tail. An overtaken page cannot replace newer live rows.
impl Page {
    fn merge(self) -> Value {
        let mut by_id = HashMap::new();
        let mut order = Vec::new();
        let mut applied = false;
        let n = self.current.len();
        let primary: HashSet<_> = self.current.iter().filter(|c| !c.tail).map(|c| &c.id).collect();
        for (i, c) in self.current.iter().chain(&self.incoming).enumerate() {
            if i < n {
                if !self.later && (!c.tail || (c.dep as f64) < self.now) {
                    continue;
                }
            } else {
                if self.later && self.primary_started && primary.contains(&c.id) {
                    continue;
                }
                applied = true;
            }
            if by_id.insert(&c.id, (i, c.dep)).is_none() {
                order.push(&c.id);
            }
        }
        order.sort_by_key(|id| by_id[id].1);
        let mut tail = Vec::new();
        let rows: Vec<_> = order
            .iter()
            .map(|id| {
                let i = by_id[id].0;
                let paged = if self.later { !primary.contains(*id) } else { i < n };
                if paged {
                    tail.push(i);
                }
                i
            })
            .collect();
        let full = self.count >= LIMIT / 2;
        let more = if self.later { rows.len() > n && full } else { self.more.unwrap_or(full) };
        json!({"rows":rows, "tail":tail, "more":more, "primaryMore":full, "canRestoreLive":applied && !self.primary_answered})
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ask(q: Value) -> Value {
        let result: Value = serde_json::from_str(&crate::answer(&json!({"board": q}).to_string())).unwrap();
        assert!(result.get("is").is_some(), "{result}");
        result["is"].clone()
    }

    #[test]
    fn changes_use_the_assignment_and_filter_by_the_platform() {
        let rows = json!([
            {"dep":10, "label":"Track 7A", "planned":"Gleis 7 B"},
            {"dep":11, "label":"Platform 8", "planned":"Voie 7"},
            {"dep":12, "label":"–", "planned":"7"},
            {"dep":13, "label":"41", "planned":"41/42"}
        ]);
        let listed = ask(json!({"list":{"rows":rows,"now":0,"edge":{"key":"7"}}}));
        assert_eq!(listed["rows"].as_array().unwrap().len(), 3);
        assert_eq!(listed["rows"][0]["changed"], false);
        assert_eq!(listed["rows"][1]["changed"], true);
        assert_eq!(listed["rows"][2]["changed"], false);
        assert_eq!(ask(json!({"list":{"rows":rows,"now":0}}))["rows"][3]["changed"], true);
    }

    #[test]
    fn platform_hints_resolve_ids_before_signs() {
        let quays = json!([{"id":"q12","sloid":"ch:1:sloid:3000:0:12","label":"Track 12A"}]);
        for hint in ["q12", "ch:1:sloid:3000:0:12", " Platform 12 ", "12B"] {
            assert_eq!(ask(json!({"hint":{"hint":hint,"quays":quays}})), "12");
        }
        assert_eq!(ask(json!({"hint":{"hint":"3","quays":quays}})), Value::Null);
        assert_eq!(ask(json!({"hint":{"hint":"ch:1:sloid:3000:0:12","quays":[]}})), Value::Null);
        assert_eq!(ask(json!({"hint":{"hint":"3","quays":[]}})), "3");
    }

    #[test]
    fn platforms_split_only_when_positions_are_known() {
        let points = json!([{"key":"A","at":[0,0]},{"key":"A","at":[0.0004,0]},{"key":"","at":[0.0001,0]}]);
        let mut quays = json!([
            {"id":"one","key":"A","at":[0,0],"station":false,"exact":true},
            {"id":"two","key":"A","at":[0.0004,0],"station":false,"exact":true},
            {"id":"loose","key":"B","at":[0.00011,0],"station":false,"exact":true},
            {"id":"unknown","key":"A","at":[0,0],"station":true,"exact":false}
        ]);
        let at = |qs: &Value| ask(json!({"edges":{"points":points,"quays":qs}}));
        assert_eq!(at(&quays), json!({"one":[0],"two":[1],"loose":[2],"unknown":[]}));
        quays[1]["exact"] = json!(false);
        assert_eq!(at(&quays)["one"], json!([0, 1]));
        assert_eq!(
            ask(json!({"platforms":{"keys":["10","A","Platform 2","Track 2C",""]}})),
            json!([{"key":"2","indices":[2,3]},{"key":"10","indices":[0]},{"key":"A","indices":[1]}])
        );
    }

    #[test]
    fn top_up_ignores_wrong_quays_duplicates_and_tomorrow() {
        let mut rows = json!([
            {"id":"a","quay":"q","dep":50}, {"id":"a","dep":50,"topUp":"q","quay":"q"},
            {"id":"b","dep":20,"topUp":"q","quay":"q"}, {"dep":12,"topUp":"q","quay":"other"},
            {"dep":86401,"topUp":"q","quay":"q"}, {"dep":50,"quay":"q","cancelled":true}
        ]);
        let order = |rows: &Value| ask(json!({"order":{"rows":rows,"selected":["q"],"now":0}}));
        assert_eq!(order(&rows), json!([2, 0, 5]));
        rows.as_array_mut().unwrap().extend(vec![json!({"dep":71,"quay":"q"}); 5]);
        assert_eq!(order(&rows), json!([0, 5, 6, 7, 8, 9, 10]));
    }

    #[test]
    fn cancelled_until_reinstated_or_past_grace() {
        let row = json!({"id":"t|day|1","dep":100,"cancelled":true});
        let saved = ask(json!({"mark":{"rows":[row]}}));
        let mark = |state: &Value, live, now| {
            ask(json!({"mark":{"state":state,"live":live,"now":now,
            "rows":[{"id":"t|day|1","dep":100},{"id":"t|day|2","dep":100},{"dep":100}]}}))
        };
        assert_eq!(mark(&saved["state"], false, 160)["marked"], json!([0]));
        assert_eq!(mark(&saved["state"], false, 161)["marked"], json!([]));
        let live = mark(&saved["state"], true, 70);
        let learned = ask(json!({"mark":{"rows":[row],"state":live["state"]}}));
        assert_eq!(mark(&learned["state"], false, 80)["marked"], json!([]));
    }

    #[test]
    fn preserve_moved_platform_fallback_accessibility_and_stable_ties() {
        let rows = json!([{"dep":10,"key":"B","planned":"A","stepFree":true},{"dep":9},
            {"dep":10,"key":"A","edges":[2]}, {"dep":12,"key":"A","edges":[1]},{"dep":20,"key":"A"}]);
        let list = |key, wheelchair| {
            ask(
                json!({"list":{"rows":rows,"now":10,"edge":{"key":key,"points":[1]},"wheelchair":wheelchair,"limit":2}}),
            )
        };
        let a = list("A", false);
        assert_eq!(
            a["rows"],
            json!([{"index":0,"repeat":0,"show":true,"changed":true},{"index":3,"repeat":1,"show":false,"changed":false}])
        );
        assert_eq!(a["active"], 4);
        assert_eq!(a["more"], true);
        assert_eq!(list("C", true)["others"], true);
        assert_eq!(list("C", true)["more"], false);
    }

    #[test]
    fn services_group_by_direction_and_cancellation() {
        let service = |dep, to, cancelled| json!({"dep":dep,"headsign":"","towards":to,"cancelled":cancelled,"category":"S","number":"1"});
        let result = ask(json!({"services":{"now":10,"rows":[service(9,"X",false),service(13,"A",false),
            service(10,"A",false),service(11,"A",true),service(12,"B",false),service(14,"C",false),service(15,"D",false)]}}));
        assert_eq!(
            result.as_array().unwrap().iter().map(|r| &r["index"]).collect::<Vec<_>>(),
            vec![&json!(2), &json!(3), &json!(4), &json!(5)]
        );
    }

    #[test]
    fn old_nearby_boards_cannot_confirm_that_no_departures_remain() {
        let shown = |age, every, count, kept, failed| {
            ask(json!({"nearby":{
            "age":age,"every":every,"count":count,"kept":kept,"failed":failed}}))
        };
        assert_eq!(shown(60, 30, 0, false, false)["kind"], "none");
        assert_eq!(shown(-61, 30, 0, false, false)["kind"], "loading");
        assert_eq!(shown(70, 60, 1, false, false)["old"], false);
        assert_eq!(shown(5, 30, 1, true, false)["old"], true);
        assert_eq!(shown(0, 30, 0, false, true)["kind"], "unavailable");
    }

    #[test]
    fn refresh_respects_visibility_and_clock_changes() {
        let turn = ask(json!({"refresh":{"background":true,"ageMs":-60000}}));
        assert_eq!(turn["asks"], false);
        assert_eq!(turn["recent"], false);
        assert_eq!(turn["reconnect"], true);
        assert_eq!(ask(json!({"refresh":{"hidden":true}}))["asks"], false);
        assert_eq!(ask(json!({"refresh":{"ageMs":29999}}))["reconnect"], false);
    }

    #[test]
    fn an_overtaken_page_keeps_fresh_rows_and_an_exhausted_tail_stays_exhausted() {
        let page =
            ask(json!({"page":{"current":[{"id":"a","dep":10}],"incoming":[{"id":"a","dep":99},{"id":"b","dep":11}],
            "count":2,"later":true,"now":0,"primaryStarted":true,"primaryAnswered":true}}));
        assert_eq!(page, json!({"rows":[0,2],"tail":[2],"more":false,"primaryMore":false,"canRestoreLive":false}));
        let refresh = ask(json!({"page":{"current":[{"id":"a","dep":10},{"id":"b","dep":11,"tail":true}],
            "incoming":[{"id":"a","dep":12}],"count":150,"later":false,"more":false,"now":10}}));
        assert_eq!(refresh["rows"], json!([1, 2]));
        assert_eq!(refresh["more"], false);
    }

    #[test]
    fn ticks_follow_the_countdown_and_expire_at_departure() {
        let tick = |now| ask(json!({"tick":{"times":[60,180],"limit":1,"now":now}}));
        assert_eq!(tick(0), 1000);
        assert_eq!(tick(1), 60000);
        assert_eq!(tick(60), 1000);
        assert_eq!(tick(181), Value::Null);
    }

    #[test]
    fn repeated_local_hours_are_different_blocks() {
        let sections = ask(json!({"sections":{"now":{"dep":0,"day":1,"hour":0},"rows":[
            {"dep":7200,"day":1,"hour":7200},{"dep":10800,"day":1,"hour":10800},{"dep":90000,"day":2,"hour":90000}]}}));
        assert_ne!(sections[0]["key"], sections[1]["key"]);
        assert_eq!(sections[2]["title"], "tomorrow");
    }
}
