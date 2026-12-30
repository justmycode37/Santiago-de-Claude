//! Only public models survive a query. Coordinates, journey times and
//! preferences live just for the call. A fresh handle distinguishes revisions.
mod transfer;
use super::station_steps::Landmarks;
use kante_ways::{Change, Prefs, Quay, Station};
use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::VecDeque;
use std::sync::{Arc, Mutex};
pub(crate) use transfer::Reroute;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    Transfer(transfer::Transfer),
    Path(transfer::Path),
    Street(transfer::Street),
    Reroute(transfer::Reroute),
    Indoor(transfer::Indoor),
    Change(Change),
    Revision {
        was: Box<Quay>,
        now: Box<Quay>,
    },
    Load(Value),
    Ask {
        id: u64,
        what: String,
        #[serde(default)]
        from: Value,
        #[serde(default)]
        to: Value,
        #[serde(default)]
        prefs: Prefs,
    },
}
pub(super) struct Model {
    pub graph: Station,
    pub names: Landmarks,
}

#[derive(Default)]
struct Models {
    last: u64,
    recent: VecDeque<(u64, Arc<Model>)>,
}
static MODELS: Mutex<Models> = Mutex::new(Models { last: 0, recent: VecDeque::new() });

pub(super) fn get(id: u64) -> Option<Arc<Model>> {
    let mut models = MODELS.lock().unwrap();
    let at = models.recent.iter().position(|(key, _)| *key == id)?;
    let entry = models.recent.remove(at)?;
    let station = entry.1.clone();
    models.recent.push_front(entry);
    Some(station)
}

pub fn answer(q: Question) -> Result<Value, String> {
    match q {
        Question::Transfer(t) => Ok(super::json(t.select())),
        Question::Path(p) => Ok(json!(p.choice())),
        Question::Street(s) => Ok(s.link()),
        Question::Reroute(r) => Ok(r.request()),
        Question::Indoor(i) => Ok(i.next()),
        Question::Change(c) => Ok(super::json(c.timing())),
        Question::Revision { was, now } => Ok(json!(now.revision(&was))),
        Question::Load(model) => {
            let graph = Station::new(&model)?;
            let names = Landmarks::new(&model, &graph.stop_nodes);
            let station = Arc::new(Model { graph, names });
            let mut models = MODELS.lock().unwrap();
            models.last += 1;
            let id = models.last;
            models.recent.push_front((id, station.clone()));
            models.recent.truncate(4);
            drop(models);
            Ok(json!({"id":id,"stopNodes":station.graph.stop_nodes}))
        }
        Question::Ask { id, what, from, to, prefs } => {
            let Some(model) = get(id) else { return Ok(json!({"expired":true})) };
            let station = &model.graph;
            Ok(match what.as_str() {
                // A walk is a route with its line on the floors; who compares many needs only the route.
                "route" | "walk" => match if what == "walk" {
                    station.walk(&from, &to, &prefs)
                } else {
                    station.route(&from, &to, &prefs)
                } {
                    Ok(r) => json!({"route":r}),
                    Err(reason) => json!({"fail":reason}),
                },
                "resolve" => json!({"ends":station.resolve(&from,&prefs.day)}),
                "snap" => json!({"hit":station.snap_to_graph(&from,&prefs.day)}),
                "sectors" => json!({"times":station.sector_times(&from,&to,&prefs)}),
                "closed" => json!({"mask":station.closed(&prefs.day)}),
                _ => return Err("unknown station question".into()),
            })
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn ask(q: Value) -> Value {
        let text = crate::answer(&json!({"ways":q}).to_string());
        let reply: Value = serde_json::from_str(&text).unwrap();
        assert!(reply.get("wrong").is_none(), "{reply}");
        reply["is"].clone()
    }

    #[test]
    fn transfer_selects_one_graph_and_only_edge_positions_pin_a_platform() {
        let pick = |from: Value, to: Value| ask(json!({"transfer": {"from":from, "to":to}}));
        let platform = json!({"key":"bern", "platform":true, "position":true});
        let spot = json!({"key":"bern", "platform":true, "position":true, "edge":true});
        let bay = json!({"key":"bern", "position":true});
        let outside = json!({"outside":true});
        assert_eq!(pick(spot.clone(), platform.clone()), json!({"key":"bern","from":"spot","to":"platform"}));
        assert_eq!(pick(outside.clone(), bay.clone()), json!({"key":"bern","from":"outside","to":"position"}));
        assert_eq!(pick(bay, outside.clone()), json!({"key":"bern","from":"position","to":"outside"}));
        let other = json!({"key":"tram","platform":true,"outside":true});
        assert_eq!(pick(other, spot), json!({"key":"bern","from":"outside","to":"spot"}));
        assert!(pick(platform, json!({"key":"tram","platform":true})).is_null());
        assert!(pick(outside.clone(), outside.clone()).is_null());
        assert!(pick(outside, json!({"key":"bern"})).is_null());
    }

    #[test]
    fn partial_routes_and_unreported_barriers_do_not_replace_directions() {
        let path = |blocked, same, points, relaxed, notice| {
            ask(json!({"path": {
                "blocked":blocked,"same":same,"points":points,"relaxed":relaxed,"withNotice":notice
            }}))
        };
        assert_eq!(path(true, false, 2, true, true), "closed");
        assert_eq!(path(false, false, 2, true, false), "warning");
        assert_eq!(path(false, false, 2, true, true), "walk");
        assert_eq!(path(false, true, 2, false, false), "empty");
        assert_eq!(path(false, false, 1, false, false), "empty");
        assert_eq!(path(false, false, 2, false, false), "walk");
    }

    #[test]
    fn links_keep_doors_and_do_not_double_back_to_old_platforms() {
        let link = |platform, gap, place, offset| {
            ask(json!({"street":{
                "platform":platform,"gapM":gap,"toPlace":place,"offsetM":offset,"rideGapM":1.
            }}))
        };
        assert_eq!(link(false, 2., false, 5.), json!({"join":true,"exact":false}));
        assert_eq!(link(false, 12., false, 5.01), json!({"join":false,"exact":true}));
        assert_eq!(link(false, 1.99, false, 0.)["join"], false);
        assert_eq!(link(false, 0., true, 0.)["join"], true);
        assert_eq!(link(true, 20., true, 0.)["join"], false);
    }

    #[test]
    fn rerouting_reserves_margin_only_for_changes_and_counts_inside_once() {
        let window = |change, last, dep: Option<f64>| {
            ask(json!({"reroute":{
                "change":change,"finalWalk":last,"departureS":dep,"nowS":100.5,"marginS":60
            }}))
        };
        assert_eq!(window(false, false, Some(200.)), json!({"time":100,"limitS":100}));
        assert_eq!(window(true, false, Some(200.))["limitS"], 40);
        assert_eq!(window(true, false, Some(101.))["limitS"], 0);
        assert!(window(false, true, Some(200.))["limitS"].is_null());
        assert!(window(true, false, None)["limitS"].is_null());
        let link = ask(json!({"reroute":{"change":true,"nowS":100,"departureS":400,"marginS":30,"insideS":85}}));
        assert_eq!(link["limitS"], 185);
    }

    #[test]
    fn indoor_rerouting_distinguishes_drift_stairs_and_arrival() {
        let mut m = json!({"now":100., "joined":false, "remainingM":60., "platformGoal":true,
            "onGoal":false,"startsOnGoal":false,"otherStairs":false,"recent":0});
        let next = |m: &Value| ask(json!({"indoor":m}));
        assert_eq!(next(&m), json!({"action":"wait","offSince":100.}));
        m["offSince"] = json!(98.);
        m["joined"] = json!(true);
        assert_eq!(next(&m)["action"], "on");
        m["sigma"] = json!(5.);
        assert_eq!(next(&m)["action"], "route");
        m["sigma"] = json!(12.);
        assert_eq!(next(&m)["action"], "on");
        m["otherStairs"] = json!(true);
        assert_eq!(next(&m)["action"], "route");
        m["recent"] = json!(4);
        assert_eq!(next(&m)["action"], "on");
        m["now"] = json!(125.);
        assert_eq!(next(&m)["action"], "route");
        m["remainingM"] = json!(12.);
        m["endM"] = json!(40.);
        assert_eq!(next(&m)["action"], "route");
        m["onGoal"] = json!(true);
        assert_eq!(next(&m), json!({"action":"on"}));
        m["onGoal"] = json!(false);
        m["sigma"] = Value::Null;
        assert_eq!(next(&m), json!({"action":"on"}));
        m["endM"] = Value::Null;
        assert_eq!(next(&m)["action"], "route");
    }

    #[test]
    fn platform_revision_wire_values() {
        for (label, expected) in [("6", "same"), ("6B", "refresh"), ("3", "platform")] {
            assert_eq!(ask(json!({"revision":{"was":{"label":"6"},"now":{"label":label}}})), expected);
        }
    }

    #[test]
    fn device_and_direct_use_the_same_walk_and_drop_old_handles() {
        let file = include_str!("../../../../../data/stations3d/zurich.js");
        let model: Value =
            serde_json::from_str(file.split_once("] = ").unwrap().1.trim().trim_end_matches(';')).unwrap();
        let direct = Station::new(&model).unwrap();
        let loaded = ask(json!({"load":model}));
        let from = json!({"stop":{"ref":"41/42","at":[95.27,91.37]}});
        let to = json!({"stop":{"ref":"14","at":[-61.62,125.39]}});
        let walk = |step_free| json!({"ask":{"id":loaded["id"],"what":"route","from":from,"to":to,"prefs":{"stepFree":step_free,"day":"2026-12-28"}}});
        for step_free in [false, true] {
            let prefs = Prefs { step_free, day: "2026-12-28".into(), ..Default::default() };
            let route = direct.route(&from, &to, &prefs).unwrap();
            let answer = ask(walk(step_free));
            assert_eq!(route.seconds, if step_free { 252 } else { 191 });
            assert_eq!(answer["route"]["seconds"], route.seconds);
            assert_eq!(answer["route"]["nodes"], json!(route.nodes));
        }
        for _ in 0..4 {
            ask(json!({"load":{"graph":{"nodes":[],"edges":[]}}}));
        }
        assert_eq!(ask(walk(false)), json!({"expired":true}));
    }
}
