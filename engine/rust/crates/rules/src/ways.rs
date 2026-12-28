//! Only public models survive a query. Coordinates, journey times and
//! preferences live just for the call. A fresh handle distinguishes revisions.
use kante_ways::{Change, Prefs, Station};
use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::VecDeque;
use std::sync::{Arc, Mutex};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    Change(Change),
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
                "route" => match station.route(&from, &to, &prefs) {
                    Ok(r) => json!({"route":r}),
                    Err(reason) => json!({"fail":reason}),
                },
                "resolve" => json!({"ends":station.resolve(&from,&prefs.day)}),
                "sectors" => json!({"times":station.sector_times(&from,&to,&prefs)}),
                "closed" => json!({"mask":station.closed(&prefs.day)}),
                _ => return Err("unknown station question".into()),
            })
        }
    }
}
