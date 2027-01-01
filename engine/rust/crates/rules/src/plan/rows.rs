//! The journeys on show, and what an answer makes of them.
use super::request::Chosen;
use super::wire::{Answer, Direction, Row, Trip};
use crate::swiss;
use std::collections::{BTreeMap, BTreeSet};

#[derive(Clone, Default)]
pub(super) struct Results {
    /// What they are for. The via is in it even where it was left out.
    pub trip: Trip,
    pub omits_via: bool,
    pub list: Vec<Row>,
    pub walk: Option<Row>,
    pub best: Option<u32>,
    /// The rides that were looked for, and the journey that has them.
    pub looked: Option<String>,
    pub wanted: Option<u32>,
    pub earlier: Option<String>,
    pub later: Option<String>,
    pub chosen: Option<Chosen>,
    pub realtime: bool,
    pub at: f64,
    /// From before, not from the engine just now.
    pub is_kept: bool,
    pub is_paged: bool,
    pub aliases: BTreeMap<String, String>,
}
impl Results {
    pub fn find(&self, key: u32) -> Option<&Row> {
        self.list.iter().chain(&self.walk).find(|j| j.key == key)
    }
    fn rows(&self) -> Vec<Row> {
        self.list.iter().chain(&self.walk).cloned().collect()
    }
    /// One from elsewhere, in the place of the same one.
    pub fn put(&mut self, row: Row) {
        if row.walk {
            self.walk = Some(row);
        } else {
            self.list.retain(|j| !j.is_same(&row));
            self.list.push(row);
            self.list.sort_by_key(|j| j.dep);
        }
    }
}

impl Row {
    fn is_same(&self, o: &Self) -> bool {
        self.id == o.id || (self.walk && o.walk) || (!self.rides.is_empty() && self.rides == o.rides)
    }
}

/// An answer. None at all: the engine has none.
#[derive(Default)]
pub(super) struct Batch {
    pub rows: Vec<Row>,
    pub chosen: Option<Chosen>,
    pub earlier: Option<String>,
    pub later: Option<String>,
    pub realtime: bool,
}
impl Batch {
    pub fn read(a: Answer) -> Self {
        let cursor = |c: Option<String>| c.filter(|c| !c.is_empty());
        Self {
            chosen: a.choice.as_deref().and_then(Chosen::read),
            rows: a.rows,
            earlier: cursor(a.earlier),
            later: cursor(a.later),
            realtime: a.realtime,
        }
    }
    /// The latest of each journey, in the order of the engine.
    fn offered(&self, by_id: &BTreeMap<&str, &Row>) -> Option<Vec<Row>> {
        let mut seen = BTreeSet::new();
        let offers = &self.chosen.as_ref()?.offers;
        let found = offers.iter().filter_map(|id| by_id.get(id.as_str())).filter(|j| seen.insert(j.key));
        Some(found.map(|&j| j.clone()).collect())
    }
}

/// The engine does not know what the app found out of a station: where its first choice is missed by now, it is the next best.
fn preferred(list: &[Row], best: &Row, arrive_by: bool) -> Row {
    if !best.missed {
        return best.clone();
    }
    let time = |j: &Row| if arrive_by { j.dep.saturating_neg() } else { j.arr };
    list.iter()
        .filter(|j| !j.missed && !j.cancelled)
        .min_by_key(|j| time(j).saturating_add(j.transfers.max(0).saturating_mul(180)))
        .unwrap_or(best)
        .clone()
}

/// Where the journeys of before are now, by id.
fn aliases(old: &Results, chosen: Option<(&Row, &Row)>, next: &Results) -> BTreeMap<String, String> {
    let on_show = next.rows();
    let moved: BTreeMap<_, _> = old
        .rows()
        .iter()
        .filter_map(|j| Some((j.id.clone(), on_show.iter().find(|n| n.is_same(j))?.id.clone())))
        .chain(chosen.map(|(was, is)| (was.id.clone(), is.id.clone())))
        .filter(|(was, is)| was != is)
        .collect();
    let mut all = moved.clone();
    let has = |id: &str| on_show.iter().any(|j| j.id == id);
    for (id, was) in &old.aliases {
        let target = moved.get(was).unwrap_or(was);
        if id != target && has(target) && !has(id) {
            all.insert(id.clone(), target.clone());
        }
    }
    all
}

/// The journeys of a new answer, and the chosen one: `keep` where there is one, which stays even if the engine does not have it any more. With `follows` the
/// one that was looked for is theirs. None: it has none.
pub(super) fn take(
    old: Option<&Results>,
    batch: Batch,
    keep: Option<&Row>,
    is_aboard: bool,
    follows: bool,
    arrive_by: bool,
) -> Option<(Results, Option<Row>)> {
    let by_id: BTreeMap<_, _> = batch.rows.iter().map(|j| (j.id.as_str(), j)).collect();
    let walk = batch.rows.iter().find(|j| j.walk).cloned();
    let list = batch.offered(&by_id).unwrap_or_else(|| batch.rows.iter().filter(|j| !j.walk).cloned().collect());
    let mut list: Vec<_> = list.into_iter().filter(|j| !j.walk).collect();
    let of = |id: &Option<String>| id.as_ref().and_then(|id| by_id.get(id.as_str())).map(|&j| j.clone());
    let best = match &batch.chosen {
        Some(c) => of(&c.best),
        None => list.first().or(walk.as_ref()).cloned(),
    }?;
    let wanted = batch.chosen.as_ref().and_then(|c| of(&c.wanted));
    let first = preferred(&list, &best, arrive_by);
    let kept = match (wanted.as_ref().filter(|_| follows), keep) {
        (Some(j), _) => Some(j.clone()),
        (None, Some(j)) if is_aboard => Some(j.clone()),
        (None, Some(j)) if j.walk => walk.clone(),
        (None, Some(j)) => Some(list.iter().find(|n| n.is_same(j)).cloned().unwrap_or_else(|| {
            list.push(j.clone());
            list.sort_by_key(|j| j.dep);
            j.clone()
        })),
        (None, None) => None,
    };
    let mut next = Results {
        list,
        walk,
        best: Some(best.key),
        wanted: wanted.as_ref().map(|j| j.key),
        earlier: batch.earlier,
        later: batch.later,
        chosen: batch.chosen,
        realtime: batch.realtime,
        ..Results::default()
    };
    if let Some(old) = old {
        next.aliases = aliases(old, keep.zip(wanted.as_ref().filter(|_| follows)), &next);
    }
    Some((next, kept.or(Some(first))))
}

/// The journeys with those of a page before or after them, the chosen one, how many are new, and the day on which the timetable begins or ends where that is why
/// there are none. `limit`: that day.
pub(super) fn add(
    old: &Results,
    batch: Batch,
    dir: Direction,
    selected: Option<&Row>,
    aboard: Option<&Row>,
    follows: bool,
    limit: Option<&str>,
) -> (Results, Option<Row>, usize, Option<String>) {
    // A ride that came again has the latest times, but the walk is the one of the plan.
    let mut by_id: BTreeMap<_, _> = old.list.iter().map(|j| (j.id.as_str(), j)).collect();
    by_id.extend(batch.rows.iter().filter(|j| !j.walk).map(|j| (j.id.as_str(), j)));
    by_id.extend(old.walk.iter().map(|j| (j.id.as_str(), j)));
    let latest = |j: &Row| by_id.get(j.id.as_str()).map_or_else(|| j.clone(), |&j| j.clone());
    let mut list = match batch.offered(&by_id) {
        Some(list) => list.into_iter().filter(|j| !j.walk).collect(),
        None => old.list.iter().map(latest).collect::<Vec<_>>(),
    };
    // Those that a refresh kept stay, and so does the one they look at.
    let shown = old.chosen.as_ref().map(|c| &c.offers);
    let mut is_mixed = false;
    for j in &old.list {
        let stays = !shown.is_some_and(|s| s.contains(&j.id)) || selected.is_some_and(|s| s.is_same(j));
        if stays && !list.iter().any(|n| n.is_same(j)) {
            list.push(latest(j));
            is_mixed = true;
        }
    }
    if is_mixed {
        list.sort_by_key(|j| j.dep);
    }
    let added = list.iter().filter(|n| !old.list.iter().any(|j| j.is_same(n))).count();
    let edge = if dir == Direction::Earlier {
        old.list.iter().min_by_key(|j| j.dep)
    } else {
        old.list.iter().max_by_key(|j| j.dep)
    };
    let end = limit.filter(|l| added == 0 && chrono::NaiveDate::parse_from_str(l, "%Y-%m-%d").is_ok()).filter(|l| {
        let day = edge.and_then(|j| swiss::day(j.dep)).map(|d| d.to_string());
        day.is_some_and(|d| if dir == Direction::Earlier { d.as_str() <= *l } else { d.as_str() >= *l })
    });

    let of = |id: &Option<String>| id.as_ref().and_then(|id| by_id.get(id.as_str())).map(|&j| j.clone());
    // (each by what it is now, under its new key)
    let again = |key: Option<u32>| key.and_then(|k| old.find(k)).map(latest);
    let choice = batch.chosen.as_ref();
    let best = choice.and_then(|c| of(&c.best)).or_else(|| again(old.best));
    let wanted = choice.and_then(|c| of(&c.wanted)).or_else(|| again(old.wanted));
    let kept = match (wanted.as_ref().filter(|_| follows), selected) {
        (Some(j), _) => Some(j.clone()),
        (None, Some(j)) if aboard.is_some_and(|a| a.key == j.key) => Some(j.clone()),
        (None, Some(j)) if j.walk => old.walk.clone(),
        (None, Some(j)) => Some(list.iter().find(|n| n.is_same(j)).unwrap_or(j).clone()),
        (None, None) => best.as_ref().map(|b| preferred(&list, b, old.trip.arrive_by)),
    };
    let mut next =
        Results { list, best: best.map(|j| j.key), wanted: wanted.map(|j| j.key), is_paged: true, ..old.clone() };
    let cursor = |c: Option<String>| c.filter(|_| end.is_none());
    match dir {
        Direction::Earlier => next.earlier = cursor(batch.earlier),
        Direction::Later => next.later = cursor(batch.later),
    }
    if batch.chosen.is_some() {
        next.chosen = batch.chosen;
    }
    next.aliases = aliases(old, None, &next);
    (next, kept, added, end.map(Into::into))
}
