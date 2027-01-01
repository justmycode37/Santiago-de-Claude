//! What a search field or a list of places on the map shows: what is looked up for the text and when, which answers count, and the order of it all.
//! One session for each field, by a number the app chose. The app tells how things stand (`Now`) and gets what to look up, what to show and when to
//! come back (`Reply`). Nothing here keeps track of answers by hand: `settle` wants what the text needs, and what is missing is asked for. docs/shared-logic.md
mod book;
mod lines;
mod places;
mod plan;
mod rank;
#[cfg(test)]
mod tests;
mod tiles;
pub(super) mod wire;

use crate::geo::Place;
use crate::hours;
use crate::search_intent as intent;
use crate::sessions::lock;
use book::{Answers, Asking, Got, What};
use plan::{Filled, Plan};
use rank::{Asked, Found, Hits, Own};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use tiles::{At, Tiles, Wanted};
use wire::*;

/// After the last letter (ms): the search, and where all of it is kept already.
const PAUSE: f64 = 200.;
const KEPT_PAUSE: f64 = 60.;
/// Nothing is shown of a new search before all of it is there, for so long.
const TOGETHER: f64 = 250.;
/// Typed again after so long, a text is looked up again.
const AGAIN: f64 = 60_000.;
/// How long an answer is waited for.
const ENGINE_MS: f64 = 4000.;
const PLATFORM_MS: f64 = 1500.;
const MAP_MS: f64 = 10_000.;
/// Places on the map: how many together are worth a list of their own.
const MANY: usize = 2;

#[derive(Default)]
struct Book {
    /// A clock that never goes back, and what the device's said.
    clock: f64,
    said: f64,
    fields: HashMap<u32, Session>,
    answers: Answers,
    tiles: Tiles,
}
static BOOK: Mutex<Option<Book>> = Mutex::new(None);

pub(super) type Question = Box<serde_json::value::RawValue>;

/// An error never quotes what they typed.
pub(super) fn answer(input: &str) -> Result<Value, String> {
    let action: Action = serde_json::from_str(input).map_err(|e| format!("cannot be read, column {}", e.column()))?;
    Ok(lock(&BOOK).get_or_insert_default().act(action))
}

impl Book {
    fn act(&mut self, action: Action) -> Value {
        match action {
            Action::Step(now) => return json!(self.step(*now)),
            Action::Map(map) => self.tiles.add(map),
            Action::Stop(field) => {
                self.fields.remove(&field.id);
            }
        }
        json!(true)
    }

    fn step(&mut self, mut q: Now) -> Reply {
        self.clock += (q.now - self.said).max(0.);
        self.said = q.now;
        let now = self.clock;
        let s = self.fields.entry(q.id).or_default();
        let did = std::mem::take(&mut q.did);
        if did.again || q.online && !s.q.online || q.engine && !s.q.engine {
            self.answers.forget_failed();
        }
        for answer in did.answers {
            self.answers.take(answer, now);
        }
        if let Some(library) = q.library.take() {
            [s.saved, s.recent] = [library.saved, library.recent].map(|l| l.into_iter().map(Own::new).collect());
        }
        s.q = q;
        let mut reply = Reply::default();
        if did.leave {
            (s.on, s.enter) = (false, false);
        }
        if let Some(f) = did.fill {
            let street = intent::fill(&f.title, f.address.is_some(), &s.plan.text);
            let town = f.address.and_then(|a| intent::town(&a)).filter(|_| street.trim() != f.title.trim());
            s.filled = town.map(|town| Filled { street: street.clone(), town });
            s.typed(&street, now, &self.answers);
            reply.text = Some(street);
        }
        if let Some(text) = did.typed {
            s.typed(&text, now, &self.answers);
        }
        if let Some(list) = did.list {
            s.plan = Plan::new(plan::of_key(&list.text), None);
            s.show = Show::default(); // (the same list again is shown again)
            (s.list, s.filled, s.on, s.began, s.begin) = (Some(list), None, true, None, now);
            s.at = At::new(&s.q);
        }
        if did.enter {
            s.enter = true;
            s.begin = s.begin.min(now);
        }
        if s.on || s.plan.text.is_empty() {
            s.settle(now, &mut self.answers, &self.tiles, &mut reply);
        }
        if let Some(pick) = did.tap {
            reply.go = Some(s.go(pick.of, pick.i));
        } else if s.enter {
            reply.go = s.enters(reply.wake.is_some());
            s.enter = reply.go.is_none();
        }
        if reply.go.is_some() {
            (s.on, reply.wake) = (false, None);
        }
        reply.wake = reply.wake.map(|at| (at - now).max(0.));
        reply.since = self.fields.values().filter_map(Session::oldest).fold(self.answers.first(), u64::min);
        reply
    }
}

#[derive(Default)]
struct Session {
    q: Now,
    /// Where they looked as the search began: a map that moves on changes nothing in it.
    at: At,
    saved: Vec<Own>,
    recent: Vec<Own>,
    /// The field is in use.
    on: bool,
    plan: Plan,
    list: Option<List>,
    filled: Option<Filled>,
    /// The last letter, when the search begins, and when it began.
    typed: f64,
    begin: f64,
    began: Option<f64>,
    /// The engine is asked for the name before that, at most twice.
    ahead: Option<f64>,
    aheads: u32,
    enter: bool,
    /// The rows on show and the text that found them.
    hits: Hits,
    hits_of: String,
    label: Option<String>,
    show: Show,
    map: Option<(MapKey, Arc<tiles::Matches>)>,
}
type MapKey = (String, Place, Option<Box4>, u32);

/// What came of a search so far.
#[derive(Default)]
struct Come {
    found: Found,
    /// The platform that was typed: it goes before all.
    platform: Hits,
    /// Where distances are measured from.
    origin: Option<Place>,
    /// The rows are of this kind.
    kind: Option<&'static str>,
    names_failed: bool,
    places_failed: bool,
    missing: Option<Say>,
}

impl Session {
    /// Where distances are measured from, and how far around the middle places are looked for (km).
    fn frame(&self) -> (Place, f64) {
        self.at.frame(self.q.field == Field::To || self.list.is_some())
    }
    fn oldest(&self) -> Option<u64> {
        self.hits.iter().filter_map(|h| h.ask).chain(self.show.lines.iter().map(|l| l.ask)).min()
    }

    fn typed(&mut self, text: &str, now: f64, answers: &Answers) {
        let same = intent::norm(text) == self.plan.text && self.list.is_none();
        let fresh = self.show.say.is_none_or(|s| s == Say::NoResults) && self.began.is_some_and(|at| now - at < AGAIN);
        if same && (self.on && self.began.is_none() || fresh) {
            self.on = true;
            return;
        }
        if self.filled.as_ref().is_some_and(|f| !f.begins(text)) {
            self.filled = None;
        }
        self.at = At::new(&self.q);
        let gap = now - self.typed;
        self.plan = Plan::new(text, self.filled.as_ref());
        (self.on, self.list, self.enter, self.typed, self.began, self.ahead) = (true, None, false, now, None, None);
        if self.plan.text.is_empty() {
            (self.hits, self.hits_of, self.label, self.aheads) = (vec![], String::new(), None, 0);
            return;
        }
        let kept = self.names().iter().all(|n| answers.has(n, now));
        self.begin = now + if kept { KEPT_PAUSE } else { PAUSE };
        let fitting = rank::narrow(&self.hits, &self.plan.folded, &self.hits_of).map_or(0, |n| n.1);
        if !kept && self.aheads < 2 && self.q.field != Field::Via && self.plan.folded.chars().count() > 1 {
            let pause = if gap < 400. { (gap * 1.3).clamp(120., 160.) } else { 120. };
            self.ahead = Some(if fitting == 0 && self.aheads == 0 { now } else { now + pause });
        }
    }

    /// What the engine is asked for by name.
    fn names(&self) -> Vec<What> {
        let p = &self.plan;
        if self.list.is_some() || p.around.is_some() || p.point.is_some() {
            return vec![];
        }
        p.names.iter().filter(|n| !n.is_empty()).map(|n| What::Find(plan::names(n))).collect()
    }

    fn settle(&mut self, now: f64, answers: &mut Answers, tiles: &Tiles, reply: &mut Reply) {
        if self.plan.text.is_empty() {
            let show = self.empty();
            return self.present(show, reply);
        }
        if self.began.is_none() && self.begin <= now {
            (self.began, self.aheads, self.ahead) = (Some(now), 0, None);
            self.at = At::new(&self.q);
        }
        let names = self.names();
        let mut a = Asking {
            answers,
            asks: &mut reply.asks,
            wake: &mut reply.wake,
            now,
            since: self.began.unwrap_or(now),
            engine: self.q.engine,
            waiting: false,
        };
        let Some(began) = self.began else {
            a.at(self.begin);
            if let Some(due) = self.ahead.filter(|_| a.engine) {
                if due > now {
                    a.at(due);
                } else if !a.answers.names_wait(now - ENGINE_MS) {
                    for name in &names {
                        if !a.answers.has(name, now) {
                            a.ask(name.clone());
                        }
                    }
                    (self.ahead, self.aheads) = (None, self.aheads + 1);
                }
            }
            let come = names.first().and_then(|n| answers.hits(n, now));
            return self.before(come, tiles, reply);
        };
        let wanted = tiles.wanted(&self.plan.text);
        let come = self.come(&wanted, tiles, &mut a);
        let waiting = a.waiting;
        let lines = self.lines(&mut a);
        if waiting && now < began + TOGETHER {
            a.at(began + TOGETHER);
            // (what was typed before, or the names alone, until then)
            let come = names.first().and_then(|n| answers.hits(n, now));
            return self.before(come, tiles, reply);
        }
        let kinds = wanted.asks_kind() || come.kind.is_some();
        self.arrange(&come, kinds);
        let failed = come.names_failed || come.places_failed;
        let say = match self.hits.is_empty() {
            _ if waiting => None,
            false => come.names_failed.then_some(Say::Partial),
            true if failed && !self.q.online => Some(Say::NoConnection),
            true if come.names_failed && come.places_failed => Some(Say::Unavailable),
            true => come.missing.or(Some(Say::NoResults)),
        };
        let show = Show { busy: waiting, say, lines, ..self.rows(come.origin) };
        self.present(show, reply);
    }

    /// Until the search has something: the names as soon as they are there, else what of the last text fits.
    fn before(&mut self, names: Option<Hits>, tiles: &Tiles, reply: &mut Reply) {
        let a_name = self.plan.category.is_none() && !tiles.wanted(&self.plan.text).asks_kind();
        if let Some(engine) = names.filter(|n| a_name && !n.is_empty()) {
            self.arrange(&Come { found: Found { engine, ..Found::default() }, ..Come::default() }, false);
        } else if let Some((hits, 1..)) = rank::narrow(&self.hits, &self.plan.folded, &self.hits_of) {
            (self.hits, self.hits_of) = (hits, self.plan.folded.clone());
        }
        let show = Show { busy: true, ..self.rows(None) };
        self.present(show, reply);
    }

    fn come(&mut self, wanted: &Wanted, tiles: &Tiles, a: &mut Asking) -> Come {
        let mut come = Come::default();
        let p = &self.plan;
        let here = self.list.as_ref().is_some_and(|l| l.here);
        if let Some((at, detail)) = &p.point {
            come.found.engine = vec![Arc::new(places::Hit::point(*at, detail))];
            return come;
        }
        let names = self.names();
        if let Some(name) = names.first() {
            let main = a.want(name.clone(), ENGINE_MS);
            come.names_failed = main.failed();
            come.found.engine = main.hits();
            if let Some(sign) = &p.platform {
                let stops = match names.get(1) {
                    Some(stop) => a.want(stop.clone(), PLATFORM_MS).hits(),
                    None => come.found.engine.clone(),
                };
                let stations = stops.iter().filter(|h| h.kind == "station").take(2).map(|h| h.found.id.clone());
                let ask = Platform { stations: stations.collect(), sign: sign.clone() };
                if !ask.stations.is_empty() {
                    come.platform = a.want(What::Platform(ask), PLATFORM_MS).hits();
                }
            }
        }
        let (mut origin, mut km) = self.frame();
        let mut center = self.at.center;
        if let Some(place) = &p.around {
            let got = a.want(What::Find(plan::names(place)), ENGINE_MS);
            if let Got::Waiting = got {
                return come;
            }
            (come.names_failed, come.places_failed) = (got.failed(), got.failed());
            let rows = got.hits();
            let name = intent::fold(place);
            let Some(at) = rows.iter().find(|h| h.title == name).or(rows.first()).and_then(|h| h.found.at) else {
                return come;
            };
            (origin, center, km, come.origin) = (at, at, 2.5, Some(at));
        }
        if let Some(c) = p.category {
            come.kind = Some(&c.label);
            let mut ask = plan::of_kind(c, center, km);
            if let Some(view) = self.at.view.filter(|_| here) {
                (ask.radius, ask.within) = (None, Some(view.into()));
            }
            let wider = !here && p.around.is_none() && km < 25.;
            let first = a.want(What::Find(ask), ENGINE_MS);
            let came = matches!(first, Got::Here(..));
            (come.places_failed, come.found.places) = (first.failed(), first.hits());
            let named = come.found.places.iter().filter(|h| !h.unnamed).count();
            if came && wider && named < 6 {
                let more = a.want(What::Find(plan::of_kind(c, center, (km * 4.).max(5.))), ENGINE_MS).hits();
                let known = |h: &Arc<places::Hit>| come.found.places.iter().any(|k| k.found.id == h.found.id);
                let more: Vec<_> = more.into_iter().filter(|h| !known(h)).collect();
                come.found.places.extend(more);
            }
        } else if p.q.chars().count() > 1 {
            let got = a.want(What::Find(plan::places(&p.q)), ENGINE_MS);
            (come.places_failed, come.found.places) = (got.failed(), got.hits());
        }
        come.found.places.retain(|h| h.fits(come.kind) && (!here || self.at.sees(h.found.at)));

        if p.around.is_some() {
            return come;
        }
        let near = self.at.center;
        let mut boxes = vec![tiles::around(near, 2.)];
        let seen = self.at.view.map(|v| tiles::clip(v, tiles::around(near, if here { 30. } else { 15. })));
        boxes.extend(seen);
        boxes.push(tiles::around(near, 10.));
        // (to a hundredth of a degree, so that a map that hardly moved asks for nothing)
        let out = |[w, s, e, n]: Box4| {
            vec![
                (w * 100.).floor() / 100.,
                (s * 100.).floor() / 100.,
                (e * 100.).ceil() / 100.,
                (n * 100.).ceil() / 100.,
            ]
        };
        let round = |p: Place| Some(Place { lat: (p.lat * 100.).round() / 100., lon: (p.lon * 100.).round() / 100. });
        let ask = MapAsk { q: p.q.clone(), near: round(near), boxes: boxes.into_iter().map(out).collect() };
        let map = a.want(What::Map(ask), MAP_MS);
        come.missing = match &map {
            Got::Here(_, e) | Got::Failed(Some(e)) => e.missing,
            _ => None,
        };
        come.found.names = map.hits();
        let shown = self.at.view.filter(|_| self.list.is_some());
        let key = (p.text.clone(), origin, shown, tiles.version);
        if self.map.as_ref().is_none_or(|m| m.0 != key) {
            self.map = Some((key, Arc::new(tiles.search(wanted, origin, shown))));
        }
        let m = &self.map.as_ref().expect("made above").1;
        come.found.kinds.clone_from(&m.kinds);
        come.found.names.extend(m.names.iter().cloned());
        come.found.toilets.clone_from(&m.toilets);
        come
    }

    fn arrange(&mut self, come: &Come, mut category: bool) {
        let (own, _) = self.frame();
        let (origin, p) = (come.origin.unwrap_or(own), &self.plan);
        let mut label = come.kind;
        let f = &come.found;
        self.hits = if let Some(list) = &self.list {
            let offices = p.category.is_some_and(|c| c.tags.iter().any(|t| t == "amenity:townhall"));
            let most = if list.here { 35 } else { 24 };
            if label.is_some() && !f.places.is_empty() {
                rank::best(&f.places, origin, offices, |at| self.at.sees(at), most)
            } else if label.is_some() {
                f.kinds.iter().take(15).cloned().collect()
            } else {
                let asked = Asked { text: &p.folded, origin, gps: None, category: true, house: None, stops: false };
                let mut all = rank::merge(f, &asked);
                all.retain(|h| h.place && (!list.here || self.at.sees(h.found.at)));
                all
            }
        } else {
            let text = intent::fold(p.names.first().map_or("", |n| n));
            // (the beginning of such a word may be a whole name)
            if label.is_some() && f.engine.first().is_some_and(|h| h.title == text) && !p.names_category() {
                (label, category) = (None, !f.kinds.is_empty());
            }
            let asked = Asked {
                text: &text,
                origin,
                gps: self.at.gps,
                category: category && (label.is_some() || !f.kinds.is_empty()),
                house: p.house.as_deref(),
                stops: p.stops,
            };
            let mut rows = come.platform.clone();
            rows.extend(rank::merge(f, &asked));
            if label.is_some() {
                let mut places = 0;
                rows.retain(|h| {
                    places += usize::from(h.place);
                    !h.place || places <= 24
                });
            }
            rows
        };
        if p.open_now {
            rank::open_first(&mut self.hits, self.q.now);
        }
        if self.list.is_some() {
            let now = self.q.now;
            self.hits.retain(|h| !p.open_now || h.open(now).and_then(|o| o.0) != Some(false));
            let near = |h: &Arc<places::Hit>| h.from(origin) <= 30_000.;
            if self.hits.iter().filter(|h| near(h)).count() >= 5 {
                self.hits.retain(near);
            }
        }
        (self.hits_of, self.label) = (p.folded.clone(), label.map(str::to_owned));
    }

    fn lines(&self, a: &mut Asking) -> Vec<LineRow> {
        let Some(q) =
            self.plan.line.as_ref().filter(|_| self.q.lines && self.q.field == Field::To && self.list.is_none())
        else {
            return vec![];
        };
        let center = self.at.center;
        let from = self.at.gps.filter(|&p| self.at.sees(Some(p))).unwrap_or(center);
        for window in lines::windows(from) {
            let Got::Here(id, e) = a.want(What::Vehicles(window), ENGINE_MS) else { return vec![] };
            let rows = lines::groups(q, from, id, &e.vehicles);
            if !rows.is_empty() {
                return rows;
            }
        }
        vec![]
    }

    /// The library that this field offers: no place twice, a category or a trip only where one can be opened.
    fn recents(&self) -> Vec<(usize, &Own)> {
        let to = self.q.field == Field::To;
        let fits = |o: &Own| match (&o.kept.key, o.kept.at) {
            (Some(key), _) => to && plan::known(key, &self.q.offers),
            (None, None) => to,
            _ => !self.saved.iter().any(|s| s.is(o)),
        };
        self.recent.iter().enumerate().filter(|(_, o)| fits(o)).collect()
    }

    fn empty(&self) -> Show {
        let mut show = Show::default();
        let recents = self.recents();
        show.recent = recents.iter().take(4).map(|r| r.0).collect();
        // (so often that it is no accident)
        let mut often: Vec<_> =
            recents.iter().skip(4).map(|(i, o)| (o.score(self.q.now), *i)).filter(|(s, _)| *s >= 1.5).collect();
        often.sort_by(|a, b| b.0.total_cmp(&a.0));
        show.frequent = often.iter().take(3).map(|r| r.1).collect();
        if matches!(self.q.field, Field::To | Field::From) {
            let (_, minute) = hours::swiss(self.q.now);
            show.offers = plan::for_you(&self.q.offers, self.q.field == Field::To, minute / 60);
        }
        show
    }

    /// The rows as they are written, and what of the library goes with the text.
    fn rows(&self, origin: Option<Place>) -> Show {
        let (own, _) = self.frame();
        let origin = origin.unwrap_or(own);
        let listed = self.list.is_some();
        let mut show = Show { category: self.label.clone(), open_now: self.plan.open_now, ..Show::default() };
        show.rows = self.hits.iter().map(|h| h.row(origin, self.q.now, listed || self.label.is_some())).collect();
        if listed {
            show.rows.iter_mut().for_each(|r| r.category = places::cuisine_or(&r.category));
            return show;
        }
        if self.q.field == Field::To {
            show.offers = plan::named(&self.plan.text, &self.q.offers);
        }
        if self.q.field != Field::Via {
            let mut recents = self.recents();
            recents.retain(|(_, o)| {
                let k = &o.kept;
                let named = k.key.as_ref().is_some_and(|key| show.offers.iter().any(|o| o.key == *key));
                !named && (k.at.is_some() || k.key.is_some() || self.at.start.is_none())
            });
            let saved = if self.q.field == Field::Saved { vec![] } else { self.saved.iter().enumerate().collect() };
            [show.saved, show.recent] = rank::own(&self.plan.folded, &self.hits, [saved, recents], self.q.now);
        }
        let places = self.hits.iter().filter(|h| h.place).count();
        let apart = matches!(self.q.field, Field::To | Field::From) && show.offers.iter().all(|o| o.addon);
        show.pins = if apart && places >= MANY { places } else { 0 };
        show
    }

    fn present(&mut self, show: Show, reply: &mut Reply) {
        if show != self.show {
            self.show = show.clone();
            reply.show = Some(show);
        }
    }

    fn go(&self, of: Of, i: usize) -> Go {
        let own = |list: &[Own]| {
            list.get(i).is_some_and(|o| o.is_place() && !matches!(o.kept.role.as_deref(), Some("home" | "work")))
        };
        let place = match of {
            Of::Row => self.hits.get(i).is_some_and(|h| h.place),
            Of::Saved => own(&self.saved),
            Of::Recent => own(&self.recent),
            _ => false,
        };
        Go { of, i, card: place && self.q.field == Field::To }
    }

    /// What Enter does, as soon as that is certain.
    fn enters(&self, waits: bool) -> Option<Go> {
        let s = &self.show;
        let first = |list: &[usize], of| list.first().map(|&i| self.go(of, i));
        if !s.lines.is_empty() {
            return Some(self.go(Of::Line, 0));
        }
        let to = self.q.field == Field::To;
        if to && !s.offers.is_empty() && !self.plan.text.is_empty() {
            return Some(self.go(Of::Offer, 0));
        }
        if self.plan.text.is_empty() {
            return Some(self.go(Of::Nothing, 0));
        }
        let certain = || {
            let near = |h: &places::Hit| self.at.gps.is_none_or(|g| h.from(g) < 30_000.);
            s.saved.is_empty()
                && s.recent.is_empty()
                && self.hits_of == self.plan.folded
                && self.map.as_ref().is_some_and(|m| m.0 .0 == self.plan.text && m.1.kinds.is_empty())
                && self.hits.first().is_some_and(|h| h.ask.is_some() && !h.place && near(h))
        };
        if (s.busy || self.plan.line.is_some() && waits) && !certain() {
            return None;
        }
        let row = |h: &Arc<places::Hit>| self.go(if s.pins > 0 && h.place { Of::Pins } else { Of::Row }, 0);
        first(&s.saved, Of::Saved)
            .or_else(|| first(&s.recent, Of::Recent))
            .or_else(|| self.hits.first().map(row))
            .or_else(|| Some(self.go(Of::Nothing, 0)))
    }
}
