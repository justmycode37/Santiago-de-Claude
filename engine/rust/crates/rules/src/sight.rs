//! What the AR camera reads: docs/ar-matching.md lists what can be asked.
use kante_sight::door::Door;
use serde::Deserialize;
use serde_json::{value::RawValue, Value};
use std::collections::HashMap;
use std::sync::{Arc, Mutex, PoisonError};

/// `{"camera":1,"ask":"sign","with":{…}}`. Each camera keeps what was made ready for it, until `forget` is asked. Two can be asked at the same time.
#[derive(Deserialize)]
pub struct Question {
    camera: u32,
    ask: String,
    with: Option<Box<RawValue>>,
}

type Cameras = HashMap<u32, Arc<Mutex<Door>>>;
static CAMERAS: Mutex<Option<Cameras>> = Mutex::new(None);

pub fn answer(q: Question) -> Result<Value, String> {
    // (a mistake in an answer leaves nothing half made)
    let mut all = CAMERAS.lock().unwrap_or_else(PoisonError::into_inner);
    let cameras = all.get_or_insert_default();
    if q.ask == "forget" {
        cameras.remove(&q.camera);
        return Ok(Value::Null);
    }
    let door = cameras.entry(q.camera).or_default().clone();
    drop(all);
    let with = q.with.as_deref().map_or("{}", RawValue::get);
    let mut door = door.lock().unwrap_or_else(PoisonError::into_inner);
    door.ask(&q.ask, with.as_bytes())
}

#[test]
fn forgetting_one_camera_cannot_clear_or_reuse_anothers_tracks() {
    use serde_json::json;
    let call = |camera: u32, ask: &str, with: Value| {
        answer(serde_json::from_value(json!({"camera":camera,"ask":ask,"with":with})).unwrap()).unwrap()
    };
    let target = || json!({"at":1.1,"road":true});
    for id in [910, 911] {
        call(id, "frame", json!({"at":1,"dets":[{"box":[0,0,1,1],"score":1}]}));
    }
    call(910, "forget", json!({}));
    assert_eq!(call(910, "target", target()), json!({"index":null}));
    assert_eq!(call(911, "target", target()), json!({"index":0}));
    for id in [910, 911] {
        call(id, "forget", json!({}));
    }
}
