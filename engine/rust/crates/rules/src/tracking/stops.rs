//! First notice of a ride. The state has the same shape as existing saved
//! reminder books. Native schedulers own the text, delivery and persistence.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
const AGAIN: f64 = 300.;
const MOVE: f64 = 30.;
const SOON: f64 = 90.;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Query {
    state: BTreeMap<String, Stop>,
    looks: Vec<Look>,
    now: f64,
    #[serde(default)]
    is_anew: bool,
}
#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct Stop {
    at: f64,
    fire: f64,
    #[serde(default)]
    is_off: bool,
    is_said: Option<bool>,
    departure: Option<f64>,
    basis: Option<String>,
    early: Option<f64>,
    is_right: Option<bool>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Look {
    key: String,
    at: f64,
    want: bool,
    basis: Option<String>,
    departure: f64,
    far: bool,
    near: bool,
    comes_at: Option<f64>,
}
impl Query {
    pub(super) fn sync(mut self) -> Value {
        let mut orders = vec![];
        let mut keys = BTreeSet::new();
        let now = self.now;
        for l in self.looks {
            let key = l.key;
            keys.insert(key.clone());
            let had = self.state.get_mut(&key);
            let prior = had.as_deref();
            let comes = l.at.max(l.comes_at.unwrap_or(l.at));
            let came_early = l.far && prior.is_some_and(|s| !s.is_off && s.fire <= now && s.is_right != Some(true));
            let early = prior.and_then(|s| {
                if came_early {
                    Some(s.fire)
                } else if s.fire > now {
                    s.early
                } else {
                    None
                }
            });
            let fire = (if l.far { now + 25. } else { now })
                .max(comes - SOON)
                .max(l.departure.min(l.at))
                .max(early.map_or(0., |at| at + AGAIN));
            let due = prior.is_none_or(|s| {
                if s.is_off {
                    return true;
                }
                if s.fire <= now {
                    return l.at - s.at >= AGAIN && l.at - now > SOON;
                }
                self.is_anew
                    || l.basis != s.basis
                    || (l.at - s.at).abs() > MOVE
                    || s.departure != Some(l.departure)
                    || l.comes_at.is_some() && (fire - s.fire).abs() > MOVE
                    || l.far && s.fire < now + 10.
            });
            if l.want && (comes > now || l.far) && (came_early || due) {
                orders.push(json!({"key":key,"book":true}));
                self.state.insert(
                    key,
                    Stop {
                        at: l.at,
                        fire,
                        is_off: false,
                        is_said: None,
                        departure: Some(l.departure),
                        basis: l.basis,
                        early,
                        is_right: None,
                    },
                );
            } else if let Some(s) = had {
                if s.fire <= now && now - s.fire < AGAIN && l.near {
                    s.is_right = Some(true)
                }
                if !l.want && !s.is_off && s.fire > now {
                    s.is_off = true;
                    orders.push(json!({"key":key,"book":false}));
                }
            }
        }
        self.state.retain(|k, s| {
            if keys.contains(k) {
                return true;
            }
            if !s.is_off && s.fire > now {
                orders.push(json!({"key":k,"book":false}))
            }
            false
        });
        json!({"state":self.state,"orders":orders})
    }
}
