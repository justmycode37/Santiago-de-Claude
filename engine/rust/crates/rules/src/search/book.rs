//! What was asked for and what came of it, kept for all fields: a text that is typed again shows its rows at once.
use super::lines::Vehicle;
use super::places::Hit;
use super::rank::Hits;
use super::wire::{Answer, Ask, Box4, Find, MapAsk, Platform, Say};
use std::collections::BTreeMap;
use std::sync::Arc;

/// So many are kept (ms, and how many).
const ROWS_MS: f64 = 600_000.;
const VEHICLES_MS: f64 = 20_000.;
const MOST: usize = 120;

#[derive(Clone, Debug, PartialEq)]
pub enum What {
    Find(Find),
    Map(MapAsk),
    Vehicles(Box4),
    Platform(Platform),
}
enum State {
    Waiting,
    /// Since then.
    Here(f64),
    Failed,
}
pub struct Entry {
    what: What,
    asked: f64,
    state: State,
    pub hits: Hits,
    pub vehicles: Vec<Vehicle>,
    pub missing: Option<Say>,
}

#[derive(Default)]
pub struct Answers {
    last: u64,
    kept: BTreeMap<u64, Entry>,
}

impl Answers {
    fn find(&self, what: &What) -> Option<(u64, &Entry)> {
        self.kept.iter().rev().find(|(_, e)| e.what == *what).map(|(&id, e)| (id, e))
    }
    /// The rows are there, and were at `since`.
    pub fn has(&self, what: &What, since: f64) -> bool {
        self.find(what).is_some_and(|(_, e)| e.fresh(since))
    }
    pub fn hits(&self, what: &What, since: f64) -> Option<Hits> {
        self.find(what).filter(|(_, e)| e.fresh(since)).map(|(_, e)| e.hits.clone())
    }
    /// A name is being looked up, since then at the earliest.
    pub fn names_wait(&self, since: f64) -> bool {
        let is_name = |e: &Entry| matches!(&e.what, What::Find(f) if f.tags.is_empty());
        self.kept.values().any(|e| matches!(e.state, State::Waiting) && e.asked >= since && is_name(e))
    }
    pub fn take(&mut self, answer: Answer, now: f64) {
        let Some(e) = self.kept.get_mut(&answer.id) else { return };
        let hit = |(i, found)| Arc::new(Hit::new(found, answer.id, i));
        e.hits = answer.rows.into_iter().enumerate().map(hit).collect();
        e.vehicles = answer.vehicles;
        e.missing = answer.missing;
        e.state = if answer.failed { State::Failed } else { State::Here(now) };
    }
    pub fn forget_failed(&mut self) {
        self.kept.retain(|_, e| !matches!(e.state, State::Failed));
    }
    pub fn first(&self) -> u64 {
        self.kept.first_key_value().map_or(self.last + 1, |(&id, _)| id)
    }
}
impl Entry {
    fn fresh(&self, since: f64) -> bool {
        let keeps = if matches!(self.what, What::Vehicles(_)) { VEHICLES_MS } else { ROWS_MS };
        matches!(self.state, State::Here(at) if at + keeps > since)
    }
}

pub enum Got<'a> {
    Here(u64, &'a Entry),
    Waiting,
    /// There may be rows that the app has of its own.
    Failed(Option<&'a Entry>),
}
impl Got<'_> {
    pub fn failed(&self) -> bool {
        matches!(self, Got::Failed(_))
    }
    pub fn hits(&self) -> Hits {
        match self {
            Got::Here(_, e) | Got::Failed(Some(e)) => e.hits.clone(),
            _ => vec![],
        }
    }
}

/// Asks for what is not there yet.
pub struct Asking<'a> {
    pub answers: &'a mut Answers,
    pub asks: &'a mut Vec<Ask>,
    pub wake: &'a mut Option<f64>,
    pub now: f64,
    /// When the search began: what was fresh then stays.
    pub since: f64,
    pub engine: bool,
    /// Something is still to come. Something did not come.
    pub waiting: bool,
}
impl Asking<'_> {
    /// Look again at this time.
    pub fn at(&mut self, at: f64) {
        *self.wake = Some(self.wake.map_or(at, |w| w.min(at)));
    }
    /// `patience`: for so long it is waited for. It may still come later.
    pub fn want(&mut self, what: What, patience: f64) -> Got<'_> {
        if !self.engine && !matches!(what, What::Map(_)) {
            return Got::Failed(None);
        }
        let known = self.answers.find(&what).filter(|(_, e)| !matches!(e.state, State::Here(_)) || e.fresh(self.since));
        let Some((id, due)) = known.map(|(id, e)| (id, e.asked + patience)) else {
            self.ask(what);
            self.at(self.now + patience);
            self.waiting = true;
            return Got::Waiting;
        };
        if matches!(self.answers.kept[&id].state, State::Waiting) {
            if due > self.now {
                self.at(due);
                self.waiting = true;
                return Got::Waiting;
            }
            return Got::Failed(None);
        }
        let e = &self.answers.kept[&id];
        match e.state {
            State::Here(_) => Got::Here(id, e),
            _ => Got::Failed(Some(e)),
        }
    }
    pub fn ask(&mut self, what: What) {
        let a = &mut *self.answers;
        a.last += 1;
        let mut ask = Ask { id: a.last, ..Ask::default() };
        match what.clone() {
            What::Find(f) => ask.find = Some(f),
            What::Map(m) => ask.map = Some(m),
            What::Vehicles(b) => ask.vehicles = Some(b.into()),
            What::Platform(p) => ask.platform = Some(p),
        }
        a.kept.retain(|_, e| e.what != what);
        while a.kept.len() >= MOST {
            a.kept.pop_first();
        }
        let asked = self.now;
        a.kept.insert(
            a.last,
            Entry { what, asked, state: State::Waiting, hits: vec![], vehicles: vec![], missing: None },
        );
        self.asks.push(ask);
    }
}
