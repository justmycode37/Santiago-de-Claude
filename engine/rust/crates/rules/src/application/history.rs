//! History is an asynchronous effect. Return depths into the desired stack,
//! never round-trip browser structured-clone payloads through JSON.
use serde::Deserialize;
use serde_json::{json, Value};

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub(crate) struct Request {
    pos: i64,
    floor: usize,
    flat: bool,
    first: usize,
    current: Vec<String>,
    want: Vec<String>,
    // First changed payload, including changes that retain the same visit ID.
    equal: usize,
}
fn common(a: &[String], b: &[String]) -> usize {
    a.iter().zip(b).take_while(|(a, b)| a == b).count()
}
impl Request {
    pub(super) fn plan(self) -> Value {
        let Self { pos, floor, flat, first, current, want, equal } = self;
        let first = first.min(want.len());
        let shared = common(&current, &want);
        let reset = if first > 0 { !flat || floor != first || shared < first } else { flat };
        let mut ops = vec![];
        let (mut at, have, base) = if reset {
            if pos > 0 {
                return json!([{"op":"back","n":pos}]);
            }
            ops.push(json!({"op":"replace","pos":0,"floor":first,"depth":first}));
            (0, first, first)
        } else {
            let mut back = current.len().saturating_sub(shared.max(floor));
            let mut have = shared;
            if back > 0 && want.len() > shared && shared >= floor {
                back -= 1;
                have += 1;
            }
            let base = floor.min(shared);
            let at = pos - back as i64;
            if back > 0 {
                ops.push(json!({"op":"back","n":back}));
            }
            if current.len() - back != have || equal < have || floor != base {
                ops.push(json!({"op":"replace","pos":at,"floor":base,"depth":have}));
            }
            (at, have, base)
        };
        for depth in have + 1..=want.len() {
            at += 1;
            ops.push(json!({"op":"push","pos":at,"floor":base,"depth":depth}));
        }
        Value::Array(ops)
    }
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Arrival {
    current: Vec<String>,
    want: Vec<String>,
    forward: i64,
    was_flat: bool,
    flat: bool,
}
impl Arrival {
    pub(super) fn arrive(self) -> Value {
        let shared = common(&self.current, &self.want);
        let stale = json!({"kind":"stale","n":self.forward});
        if self.was_flat && !self.flat && self.forward > 0 {
            return stale;
        }
        if shared == self.current.len() {
            if shared == self.want.len() {
                json!({"kind":"same"})
            } else {
                json!({"kind":"reopen","from":shared})
            }
        } else if shared != self.want.len() && self.forward > 0 {
            stale
        } else {
            json!({"kind":"close","close":self.current.len()-shared})
        }
    }
}
