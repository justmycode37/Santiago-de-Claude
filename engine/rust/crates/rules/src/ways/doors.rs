//! The best doors for a walk to a train, from one, or from train to train at a change.
use kante_ways::{End, Prefs, Station};
use serde::Serialize;
use serde_json::{json, Value};

/// A walk that breaks a preference comes after all that keep them.
const RELAXED_S: f64 = 100_000.;

/// One end of the walk for each coach in question, by its doors. Any other place is its own only choice.
struct Side {
    coaches: Vec<Vec<Value>>,
    train: bool,
    /// Right at the door, and not only in its sector.
    exact: bool,
}
impl Side {
    fn new(end: &Value) -> Self {
        let Some(coaches) = end["doors"].as_array() else {
            return Self { coaches: vec![vec![end.clone()]], train: false, exact: false };
        };
        let stop = |door: &Value| {
            let stop = &end["stop"];
            json!({"stop":{"uic":stop["uic"],"ref":stop["ref"],"at":door["xy"],"sector":door["sector"]}})
        };
        let coaches = coaches.iter().map(|doors| doors.as_array().into_iter().flatten().map(stop).collect()).collect();
        Self { coaches, train: true, exact: end["exact"] == true }
    }
    fn reached(&self, end: &End) -> bool {
        !self.train || end.at || !self.exact && end.sectors.as_ref().is_some_and(|s| !s.is_empty())
    }
}

#[derive(Serialize)]
pub(super) struct Walk {
    pub from: usize,
    pub to: usize,
    pub seconds: u32,
    /// How it compares with others.
    pub rank: f64,
}

/// `[a][b]`: the shortest walk from coach `a` to coach `b` and the doors it takes, or nothing if there is none.
pub(super) fn walks(station: &Station, from: &Value, to: &Value, prefs: &Prefs) -> Vec<Vec<Option<Walk>>> {
    let (from, to) = (Side::new(from), Side::new(to));
    let walk = |a: &[Value], b: &[Value]| {
        let pairs = (0..a.len()).flat_map(|i| (0..b.len()).map(move |j| (i, j)));
        let walks = pairs.filter_map(|(i, j)| {
            let r = station.route(&a[i], &b[j], prefs).ok()?;
            let there = !r.incomplete && from.reached(&r.src_cand) && to.reached(&r.dst_cand);
            let rank = f64::from(r.seconds) + if r.relaxed.is_empty() { 0. } else { RELAXED_S };
            there.then_some(Walk { from: i, to: j, seconds: r.seconds, rank })
        });
        walks.min_by(|a, b| a.rank.total_cmp(&b.rank))
    };
    from.coaches.iter().map(|a| to.coaches.iter().map(|b| walk(a, b)).collect()).collect()
}

/// `best`: the two coaches with the shortest of all walks.
pub(super) fn answer(station: &Station, from: &Value, to: &Value, prefs: &Prefs) -> Value {
    let walks = walks(station, from, to, prefs);
    let all = walks.iter().enumerate().flat_map(|(a, row)| row.iter().enumerate().map(move |(b, w)| (a, b, w)));
    let best = all.filter_map(|(a, b, w)| Some((a, b, w.as_ref()?.rank))).min_by(|x, y| x.2.total_cmp(&y.2));
    json!({"walks":walks,"best":best.map(|(a, b, _)| [a, b])})
}
