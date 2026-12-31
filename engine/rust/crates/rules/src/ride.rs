//! Which trip is moving with the traveller? Fixes and confirmation use milliseconds,
//! stop times and scores use seconds. The apps keep the fixes and trips, `watch` the session.
mod fixes;
mod line;
mod pick;
#[cfg(test)]
mod tests;
mod trip;
mod watch;

use fixes::{heading, motion, pace, recent, Fix};
use line::Point;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::HashSet;
use trip::{Candidate, Match, Trip};

const RIVAL_S: f64 = 40.0;

#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
enum Ask {
    Detect,
    Rank,
    Snapshot,
    Nearby,
    Watch,
    Pick,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Question {
    ask: Ask,
    watch: Option<Box<watch::Event>>,
    pick: Option<Box<pick::Search>>,
    #[serde(default)]
    fixes: Vec<Fix>,
    now: f64,
    #[serde(default)]
    cands: Vec<Candidate>,
    dest: Option<Point>,
    #[serde(default)]
    crowded: bool,
}

#[derive(Debug, PartialEq, Deserialize, Serialize)]
struct Seen {
    key: String,
    at: f64,
    n: u32,
}

#[derive(Copy, Clone, Serialize)]
#[serde(tag = "kind", rename_all = "lowercase")]
enum Decision<'a> {
    Still,
    None,
    Unsure,
    Planned { key: &'a str, score: f64, strong: bool },
    Ride { index: usize, r#match: Match<'a> },
}

impl Decision<'_> {
    fn confirm(self, seen: Option<Seen>, at: f64) -> Option<Seen> {
        let Self::Ride { r#match: m, .. } = self else { return None };
        let Some(last) = seen.filter(|s| s.key == m.key && at - s.at <= 90_000.) else {
            return Some(Seen { key: m.key.into(), at, n: 1 });
        };
        if at - last.at < 15_000. {
            return Some(last);
        }
        Some(Seen { at, n: last.n.saturating_add(1), ..last })
    }
}

impl Question {
    pub(super) fn answer(mut self) -> Value {
        if matches!(self.ask, Ask::Pick) {
            return self.pick.map_or(Value::Null, |search| search.picks());
        }
        if matches!(self.ask, Ask::Watch) {
            return self.watch.take().map_or(Value::Null, |event| event.apply(self));
        }
        if matches!(self.ask, Ask::Snapshot | Ask::Nearby) {
            let Some(z) = self.fixes.last() else { return Value::Null };
            let Some(trip) = self.cands.first().and_then(Trip::new) else { return Value::Null };
            let nearby = matches!(self.ask, Ask::Nearby);
            return super::json(trip.scan(z, heading(&self.fixes), self.now, self.dest, nearby));
        }
        for (i, f) in self.fixes.iter_mut().enumerate() {
            f.index = i;
        }
        self.fixes.sort_by(|a, b| a.t.total_cmp(&b.t));
        self.fixes.retain(|f| f.t <= self.now + 5000.);
        // Nearby can still use a coarse fix that would spoil the motion test.
        let latest = self.fixes.last().filter(|_| matches!(self.ask, Ask::Rank)).map(|&z| (z, heading(&self.fixes)));
        let win = recent(&mut self.fixes, self.now);
        let movement = motion(win, self.now);
        if matches!(self.ask, Ask::Rank) {
            return rank(&self.cands, win, movement.is_some(), latest, self.now, self.dest);
        }

        let (local, decision) = if movement.is_some() {
            detect(&self.cands, win, self.now, self.crowded)
        } else {
            (Decision::Still, Decision::Still)
        };
        let indices: Vec<_> = win.iter().map(|f| f.index).collect();
        json!({"indices": indices, "heading": heading(win), "motion": movement, "local": local,
            "decision": decision})
    }
}

fn detect<'a>(cands: &'a [Candidate], win: &[Fix], now: f64, crowded: bool) -> (Decision<'a>, Decision<'a>) {
    use Decision::*;
    let crowded = crowded || cands.iter().any(|c| c.unknown);
    let mut planned = HashSet::new();
    let best = cands
        .iter()
        .filter(|c| c.planned)
        .filter_map(|c| {
            let m = Trip::new(c)?.track(win, now)?;
            planned.insert(m.key);
            Some(m)
        })
        .min_by(|a, b| a.score.total_cmp(&b.score));
    let local = best.map_or(None, |m| Planned { key: m.key, score: m.score, strong: m.score < RIVAL_S });
    if matches!(local, Planned { strong: true, .. }) {
        return (local, local);
    }
    if crowded {
        return (local, Unsure);
    }
    // Only a planned section that still fits takes precedence over its full trip.
    let fits: Vec<_> = cands
        .iter()
        .enumerate()
        .filter(|(_, c)| !c.planned && !planned.contains(c.key.as_str()))
        .filter_map(|(i, c)| Some((i, Trip::new(c)?.track(win, now)?)))
        .collect();
    let Some(&(index, m)) = fits.iter().min_by(|a, b| a.1.score.total_cmp(&b.1.score)) else {
        return (local, local);
    };
    let decision = if best.is_some_and(|p| p.score <= m.score) {
        local
    } else if best.is_some_and(|p| p.score - m.score < RIVAL_S)
        || fits.iter().any(|(_, other)| other.key != m.key && other.score - m.score < RIVAL_S)
    {
        Unsure
    } else {
        Ride { index, r#match: m }
    };
    (local, decision)
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Ranked<'a> {
    index: usize,
    r#match: Match<'a>,
    score: f64,
    track: bool,
    #[serde(flatten)]
    details: trip::Details,
}

fn rank(
    cands: &[Candidate],
    win: &[Fix],
    moving: bool,
    latest: Option<(Fix, Option<f64>)>,
    now: f64,
    dest: Option<Point>,
) -> Value {
    let mut seen = HashSet::new();
    let mut ranked: Vec<_> = cands
        .iter()
        .enumerate()
        .filter(|(_, c)| seen.insert(&c.key))
        .filter_map(|(index, c)| {
            let (z, head) = latest.as_ref()?;
            let trip = Trip::new(c)?;
            let track = if moving { trip.track(win, now) } else { None };
            let near = trip.scan(z, *head, now, dest, true);
            let m = track.or_else(|| near.as_ref().map(|n| n.r#match))?;
            Some(Ranked {
                index,
                r#match: m,
                score: m.score,
                track: track.is_some(),
                details: near.and_then(|n| n.details).unwrap_or_default(),
            })
        })
        .collect();
    ranked.sort_by(|a, b| b.track.cmp(&a.track).then_with(|| a.score.total_cmp(&b.score)));
    let sure =
        ranked.first().is_some_and(|first| first.track && ranked[1..].iter().all(|x| x.score - first.score >= RIVAL_S));
    ranked.truncate(8);
    json!({"ranked": ranked, "sure": sure, "moving": moving, "pace": pace(win, now, moving)})
}
