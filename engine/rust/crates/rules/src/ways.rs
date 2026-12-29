//! Only public models survive a query. Coordinates, journey times and
//! preferences live just for the call. A fresh handle distinguishes revisions.
use kante_ways::{Change, Prefs, Quay, Station};
use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::VecDeque;
use std::sync::{Arc, Mutex};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    Change(Change),
    Moved {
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
#[derive(Default)]
struct Models {
    last: u64,
    recent: VecDeque<(u64, Arc<Station>)>,
}
static MODELS: Mutex<Models> = Mutex::new(Models { last: 0, recent: VecDeque::new() });

pub fn answer(q: Question) -> Result<Value, String> {
    match q {
        Question::Change(c) => Ok(super::json(c.timing())),
        Question::Moved { was, now } => Ok(json!(now.moved_from(&was))),
        Question::Load(model) => {
            let station = Arc::new(Station::new(&model)?);
            let mut models = MODELS.lock().unwrap();
            models.last += 1;
            let id = models.last;
            models.recent.push_front((id, station.clone()));
            models.recent.truncate(4);
            drop(models);
            Ok(json!({"id":id,"stopNodes":station.stop_nodes}))
        }
        Question::Ask { id, what, from, to, prefs } => {
            let station = {
                let mut models = MODELS.lock().unwrap();
                let Some(at) = models.recent.iter().position(|(key, _)| *key == id) else {
                    return Ok(json!({"expired":true}));
                };
                let entry = models.recent.remove(at).unwrap();
                let station = entry.1.clone();
                models.recent.push_front(entry);
                station
            };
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
