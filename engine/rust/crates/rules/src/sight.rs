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
