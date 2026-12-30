//! Per-camera history of stop signs, keyed by stable stop IDs rather than each frame's distance order.
//! Keep scores and times only. OCR text, image regions and stop objects stay with the host.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::HashMap;

pub(super) const NAME_SECONDS: f64 = 12.;
pub(super) const EDGE_SECONDS: f64 = 20.;

pub(super) fn fresh(age: f64, limit: f64, still: bool) -> bool {
    age >= 0. && (still || age < limit)
}

#[derive(Deserialize)]
struct Hit {
    id: String,
    score: f64,
}

#[derive(Deserialize)]
struct Edge {
    maybe: bool,
    destination: Option<String>,
}

#[derive(Deserialize)]
pub(super) struct Frame {
    /// Seconds from the same clock for this camera, reset on a change of image source.
    at: f64,
    still: bool,
    name: Option<Hit>,
    sure: bool,
    #[serde(default)]
    others: Vec<Hit>,
    likely: Option<String>,
    #[serde(default)]
    conflict: bool,
    edge: Option<Edge>,
    /// Current display order without GPS. Omitted when the position is known.
    earlier: Option<Vec<String>>,
}

#[derive(Clone, Copy, Serialize)]
struct Name {
    score: f64,
    at: f64,
    named: bool,
    sure: bool,
}

#[derive(Default)]
pub(super) struct History {
    names: HashMap<String, Name>,
    labels: HashMap<String, (f64, bool)>,
    last: Option<f64>,
}

impl History {
    pub(super) fn accumulate(&mut self, q: Frame) -> Value {
        let at = q.at;
        if self.last.is_some_and(|last| at < last) {
            return json!({"stale":true});
        }
        self.last = Some(at);
        self.names.retain(|_, n| fresh(at - n.at, NAME_SECONDS, q.still));
        self.labels.retain(|_, (t, _)| fresh(at - *t, EDGE_SECONDS, q.still));

        let mut order = vec![];
        let mut updates = vec![];
        for (named, h) in q.name.iter().map(|h| (true, h)).chain(q.others.iter().map(|h| (false, h))) {
            if order.contains(&h.id) {
                continue;
            }
            order.push(h.id.clone());
            let mut n = Name { score: h.score, at, named, sure: named && q.sure };
            if let Some(old) = self.names.get(&h.id) {
                if named && !q.sure && old.sure {
                    // A weaker re-read of the same name neither undoes nor prolongs a clear reading.
                    n = *old;
                } else if !named && h.score < old.score {
                    // Ambiguity revokes recognition, retaining only the stronger score for ranking.
                    (n.score, n.at) = (old.score, old.at);
                }
            }
            self.names.insert(h.id.clone(), n);
            updates.push(json!({"id": h.id, "read": n}));
        }

        // A board naming several destinations or conflicting with GPS cannot identify a nearby post.
        let target = if q.conflict {
            None
        } else if let Some(h) = &q.name {
            Some(&h.id)
        } else if q.others.is_empty() {
            q.likely.as_ref()
        } else {
            None
        };
        let accept_edge = match (target, q.edge) {
            (Some(_), Some(e)) if e.destination.is_some() => true,
            (Some(id), Some(e)) if !e.maybe || !self.labels.get(id).is_some_and(|&(_, sure)| sure) => {
                self.labels.insert(id.clone(), (at, !e.maybe));
                true
            }
            _ => false,
        };
        let candidates = q.earlier.filter(|_| !order.is_empty()).map(|earlier| {
            order.truncate(8);
            for id in earlier {
                if order.len() == 12 {
                    break;
                }
                if self.names.contains_key(&id) && !order.contains(&id) {
                    order.push(id);
                }
            }
            order
        });
        json!({"stale":false,"updates":updates,"target":target,"acceptEdge":accept_edge,"candidates":candidates})
    }
}

/// Manual confirmation and the capture callback are native. Neither gallery pictures nor
/// a vehicle display can count as a live reading of the station someone is standing in.
#[derive(Deserialize)]
pub(super) struct Capture {
    live: bool,
    still: bool,
    vehicles: bool,
    age: f64,
}

pub(super) fn capture(q: Capture) -> Value {
    json!({"accept":q.live && !q.still && !q.vehicles && (0.0..=8.).contains(&q.age)})
}

#[derive(Deserialize)]
struct Fix {
    at: f64,
    accuracy: Option<f64>,
    /// Metres beyond the station footprint. Absent if the model has no usable bounds.
    outside: Option<f64>,
}

/// Signs awaiting a station view have no position of their own. The host holds the text.
/// Only times, accuracy and distance outside the station footprint are needed for admission.
#[derive(Deserialize)]
pub(super) struct Pending {
    now: f64,
    times: Vec<f64>,
    fix: Option<Fix>,
    far: Option<f64>,
}

pub(super) fn pending(q: Pending) -> Value {
    let mut far = q.far;
    let recent = q.fix.as_ref().filter(|fix| {
        let Some(outside) = fix.outside.filter(|m| *m >= 0.) else { return false };
        let accuracy = fix.accuracy.filter(|m| *m >= 0.);
        if fix.at <= q.now && outside - accuracy.unwrap_or(0.) > 50. {
            far = Some(far.map_or(fix.at, |last| last.max(fix.at)));
        }
        (0.0..=30.).contains(&(q.now - fix.at)) && accuracy.is_some_and(|m| m <= 40. && outside + m <= 50.)
    });
    let mut keep = vec![];
    let mut take = vec![];
    for (i, &t) in q
        .times
        .iter()
        .enumerate()
        .rev()
        .filter(|&(_, &t)| (0.0..=120.).contains(&(q.now - t)) && far.is_none_or(|last| t > last))
        .take(5)
    {
        if recent.is_some_and(|fix| (fix.at - t).abs() <= 90.) {
            take.push(i);
        } else {
            keep.push(i);
        }
    }
    keep.reverse();
    take.reverse();
    json!({"keep":keep,"take":take,"far":far,"near":recent.is_some(),"weight":0.6})
}

/// A station's repeat window starts at the first accepted reading. Repeats never extend it.
/// A delayed reading is compared at capture time, including against a newer direct reading.
#[derive(Deserialize)]
pub(super) struct Reading {
    now: f64,
    at: f64,
    key: String,
    seen: HashMap<String, f64>,
}
pub(super) fn repeat(mut q: Reading) -> Value {
    q.seen.retain(|_, t| *t <= q.now && q.at - *t <= 15.);
    let previous = q.seen.get(&q.key).copied();
    let repeated = q.at > q.now || previous.is_some_and(|t| (q.at - t).abs() <= 15.);
    if !repeated {
        q.seen.insert(q.key, previous.map_or(q.at, |t| t.max(q.at)));
    }
    json!({"seen":q.seen,"repeated":repeated})
}
