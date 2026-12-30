//! Rides that stop at another platform by now, and the walks that leaves to be routed again.
use super::*;
use kante_ways::{Quay, Revision};

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
struct Platform {
    label: String,
    station_id: String,
    id: String,
    sloid: String,
    sectors: String,
    level: Option<f64>,
    /// Only an actual edge position.
    pos: Option<Point>,
}
impl Platform {
    fn quay(&self) -> Quay {
        let p = self.clone();
        Quay {
            label: p.label,
            station_id: p.station_id,
            id: p.id,
            sloid: p.sloid,
            sectors: p.sectors,
            level: p.level,
            pos: p.pos.map(|p| [p.lat, p.lon]),
        }
    }
}

/// Where a ride is boarded or left: as the row has it, and by its trip now.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase", default)]
struct Halt {
    was: Platform,
    now: Platform,
    /// Where exactly that is. Without both of them another platform is taken to be elsewhere.
    was_at: Option<Point>,
    now_at: Option<Point>,
    /// The floor to walk from or to there.
    floor: f64,
}
impl Halt {
    fn revision(&self) -> Revision {
        self.now.quay().revision(&self.was.quay())
    }
    fn stays_put(&self) -> bool {
        same(self.was_at.as_ref(), self.now_at.as_ref())
    }
}
fn same(a: Option<&Point>, b: Option<&Point>) -> bool {
    a.zip(b).is_some_and(|(a, b)| a.lat == b.lat && a.lon == b.lon)
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Link {
    kind: Kind,
    /// Of a ride.
    board: Option<Halt>,
    alight: Option<Halt>,
    /// Of a walk: where it begins and ends.
    from: Option<Point>,
    to: Option<Point>,
    /// They are on this walk, routed again from where they were.
    #[serde(default)]
    walked: bool,
    /// It leads to another platform already, and nobody knows the way.
    #[serde(default)]
    unknown: bool,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Moved {
    steps: Vec<Link>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub(super) struct Moves {
    rides: Vec<Shifted>,
    walks: Vec<Rewalk>,
}
/// A ride with another platform: which of its ends has moved to another place, too.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Shifted {
    step: usize,
    board: bool,
    alight: bool,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Rewalk {
    step: usize,
    from: Option<Point>,
    to: Option<Point>,
    /// It is the same platform after all: there is nothing to walk.
    none: bool,
    /// To or from a platform of another name. Until its way is known, the old directions must not be followed.
    platform: bool,
}

impl Moved {
    pub(super) fn moves(self) -> Moves {
        let steps = &self.steps;
        let mut out = Moves::default();
        let foot =
            |i: Option<usize>| i.filter(|&i| steps.get(i).is_some_and(|s| matches!(s.kind, Kind::Walk | Kind::Change)));
        let mut walks: std::collections::BTreeMap<usize, Rewalk> = Default::default();
        for (i, s) in steps.iter().enumerate().filter(|(_, s)| s.kind == Kind::Ride) {
            let mut shifted = Shifted { step: i, board: false, alight: false };
            let mut revised = false;
            for boards in [true, false] {
                let end = if boards { &s.board } else { &s.alight };
                let Some(halt) = end else { continue };
                let revision = halt.revision();
                if revision == Revision::Same {
                    continue;
                }
                revised = true;
                let put = halt.stays_put();
                *(if boards { &mut shifted.board } else { &mut shifted.alight }) = !put;
                let beside = if boards { i.checked_sub(1) } else { Some(i + 1) };
                let Some(k) = foot(beside) else { continue };
                let w = &steps[k];
                let platform = revision == Revision::Platform;
                // Between two platforms the directions go by their names, too. Elsewhere only the place counts,
                // and what is behind them on their way does not.
                let expired = match (put, w.walked) {
                    (true, false) => w.kind == Kind::Change,
                    (true, true) => boards && platform,
                    (false, walked) => boards || !walked,
                };
                if let Some(r) = walks.get_mut(&k) {
                    r.platform |= platform;
                } else if expired {
                    let (from, to) = (w.from.clone(), w.to.clone());
                    walks.insert(k, Rewalk { step: k, from, to, none: false, platform });
                } else {
                    continue;
                }
                if !put && (boards || !w.walked) {
                    let r = walks.get_mut(&k).unwrap();
                    *(if boards { &mut r.to } else { &mut r.from }) = halt.now_at.clone();
                }
            }
            if revised {
                out.rides.push(shifted);
            }
        }
        out.walks = walks
            .into_values()
            .map(|mut r| {
                let floor = |h: Option<&Halt>| h.map_or(0., |h| h.floor);
                let before = r.step.checked_sub(1).and_then(|i| steps[i].alight.as_ref());
                let after = steps.get(r.step + 1).and_then(|s| s.board.as_ref());
                r.none = same(r.from.as_ref(), r.to.as_ref()) && floor(before) == floor(after);
                r.platform = !r.none && (r.platform || steps[r.step].unknown);
                r
            })
            .collect();
        out
    }
}
