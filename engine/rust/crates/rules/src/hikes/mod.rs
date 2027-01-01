//! The hikes: swisstopo's signed routes, looked for in view or by name, and theirs from GPX files, which stay on the device. One session by a number the
//! app chose. The app tells how things stand (`Now`), does what the answer says (`Reply`) and draws. docs/shared-logic.md
mod gpx;
mod swisstopo;
#[cfg(test)]
mod tests;
mod trail;
mod walk;
pub(super) mod wire;

use crate::sessions::{lock, ticket, Sessions};
use crate::sports::wire::Bounds;
use base64::Engine;
use kante_fares::day;
use serde_json::{json, Value};
use std::collections::{BTreeSet, HashMap};
use trail::{minutes, rounded, sign, title, Hike as Kept};
use walk::Says;
use wire::*;

/// Further out the map shows too many routes for a list.
const MIN_ZOOM: f64 = 9.;
/// So long after the last letter a name is looked for (ms).
const TYPING_MS: f64 = 300.;
const MAX_FILE: usize = 50_000_000;
/// The exact position is wanted so near a hike's box (m).
const AROUND_M: f64 = 1000.;
/// The time of arrival moves on, also without a fix (s).
const AGAIN_S: f64 = 30.;
/// What a hike's estimate counts with (km/h): the "normal" of Settings.
const USUAL_KMH: f64 = 4.7;

static SESSIONS: Sessions<Session> = Sessions::new();

/// Read by itself, as serde's own words may quote what they could not read.
pub(super) type Question = Box<serde_json::value::RawValue>;

/// An error never quotes a position.
pub(super) fn answer(input: &str) -> Result<Value, String> {
    let action: Action = serde_json::from_str(input).map_err(|e| format!("cannot be read, column {}", e.column()))?;
    Ok(match action {
        Action::Step(q) => json!(lock(&SESSIONS.get(q.id)).step(*q)?),
        Action::Gpx(q) => json!(SESSIONS.peek(q.id).and_then(|s| lock(&s).gpx(&q.hike))),
        Action::Stop(q) => json!(SESSIONS.end(q.id).is_some()),
    })
}

enum Want {
    List(Look),
    Route(String),
    /// For the hike shown as so many were.
    Heights(u32),
}
/// What the list shows of the signed routes, in this language.
#[derive(Clone, Debug, PartialEq)]
enum Look {
    Name(String, String),
    View(Bounds, String),
    Far,
}
/// What a change was, to say if it cannot be stored, and how all was before.
struct Change {
    of: Say,
    id: String,
    mine: Vec<Kept>,
    shown: Option<(Kept, Option<Profile>)>,
}

#[derive(Default)]
struct Session {
    mine: Vec<Kept>,
    unsaved: BTreeSet<String>,
    kept: Option<String>,
    damaged: bool,
    change: Option<Change>,
    asked: HashMap<u64, Want>,

    look: Option<Look>,
    /// When it is asked for.
    due: Option<f64>,
    found: Vec<Row>,
    state: Found,
    told: Option<List>,

    /// The hike asked for, how far that is, and how many were shown.
    open: Option<String>,
    page: Page,
    shown: Option<Kept>,
    count: u32,
    measuring: bool,
    profile: Option<Profile>,
    is_told: bool,

    /// The line walked, kept while the page is closed, for when it is opened again.
    trek: Option<Trek>,
    around: bool,
}
struct Trek {
    of: Kept,
    line: Vec<walk::Point>,
    box_: [f64; 4],
    walk: Option<walk::Walk>,
}

impl Session {
    fn step(&mut self, mut q: Now) -> Result<Reply, String> {
        if !q.now.is_finite() || !q.offset.is_finite() {
            return Err("a clock that says nothing".into());
        }
        let mut r = Reply::default();
        self.read(q.kept.take());
        if q.did.failed {
            self.undo(&mut r);
        } else {
            self.change = None;
        }
        if let Some(f) = q.did.file.take() {
            self.answered(f, &mut r);
        }
        if let Some(f) = q.did.import.take() {
            self.import(&f, &q, &mut r);
        }
        self.show(&q, &mut r);
        self.changed(&q, &mut r);
        self.look(&q, &mut r);
        self.walk(&q, &mut r);
        self.tell(&q, &mut r);
        Ok(r)
    }

    fn ask(&mut self, want: Want, url: String, body: Option<String>, r: &mut Reply) {
        let id = ticket();
        self.asked.insert(id, want);
        r.ask.push(Ask { id, url, body });
    }
    fn answered(&mut self, f: File, r: &mut Reply) {
        let Some(want) = self.asked.remove(&f.id) else { return };
        let text = f.text.as_deref();
        match want {
            Want::List(look) if self.look.as_ref() == Some(&look) => {
                let rows = text.and_then(swisstopo::rows);
                self.state = if rows.is_some() { Found::Ready } else { Found::Lost };
                self.found = rows.unwrap_or_default();
            }
            Want::Route(id) if self.open.as_deref() == Some(&id) && self.page == Page::Loading => {
                match text.and_then(|t| swisstopo::hike(t, id.strip_prefix("s:")?)) {
                    Some(hike) => self.present(hike, r),
                    None => self.page = Page::Lost,
                }
            }
            Want::Heights(count) if self.count == count => {
                let measured = text.and_then(swisstopo::heights_read);
                let along = self.shown.as_ref().and_then(|h| h.trail.heights(&measured?));
                (self.measuring, self.is_told) = (false, false);
                self.profile = along.or(self.profile.take());
            }
            _ => {}
        }
    }

    // MARK: Theirs

    fn read(&mut self, kept: Option<String>) {
        let Some(text) = kept.filter(|t| self.kept.as_ref() != Some(t)) else { return };
        let (hikes, is_whole) = trail::read(&text);
        self.damaged = !is_whole;
        let unsaved = self.mine.drain(..).filter(|h| self.unsaved.contains(&h.id));
        let mut mine: Vec<_> = unsaved.collect();
        mine.extend(hikes);
        (self.mine, self.kept) = (mine, Some(text));
    }
    fn text(&self) -> String {
        trail::write(self.mine.iter().filter(|h| !self.unsaved.contains(&h.id)))
    }
    fn store(&mut self, change: Change, r: &mut Reply) {
        if self.unsaved.contains(&change.id) {
            return;
        }
        let text = self.text();
        r.keep = Some(text.clone());
        r.damaged = std::mem::take(&mut self.damaged);
        (self.kept, self.change) = (Some(text), Some(change));
    }
    fn before(&self, of: Say, id: &str) -> Change {
        let shown = self.shown.clone().map(|h| (h, self.profile.clone()));
        Change { of, id: id.into(), mine: self.mine.clone(), shown }
    }
    fn undo(&mut self, r: &mut Reply) {
        let Some(c) = self.change.take() else { return };
        // (what is stored is not known any more: the next text counts, whatever it is)
        self.kept = None;
        r.say = Some(c.of);
        if c.of == Say::NotKept {
            self.unsaved.insert(c.id);
            return;
        }
        self.mine = c.mine;
        if let (Some((hike, profile)), true) = (c.shown, self.shown.is_some()) {
            (self.shown, self.profile, self.is_told) = (Some(hike), profile, false);
            self.set_out();
        }
    }
    fn import(&mut self, f: &Import, q: &Now, r: &mut Reply) {
        let bytes = base64::engine::general_purpose::STANDARD.decode(f.bytes.as_bytes()).unwrap_or_default();
        if bytes.len() > MAX_FILE {
            r.say = Some(Say::TooBig);
            return;
        }
        let Some(file) = gpx::read(&gpx::decode(&bytes)) else {
            r.say = Some(Say::NoTrack);
            return;
        };
        let bare = f.name.len().checked_sub(4).filter(|i| f.name.get(*i..).is_some_and(|e| e.eq_ignore_ascii_case(".gpx")));
        let named = if file.name.is_empty() { &f.name[..bare.unwrap_or(f.name.len())] } else { &file.name };
        let (name, stretch) = title(named);
        let hike = Kept {
            id: format!("g:{:x}{:x}", q.now.max(0.) as u64, ticket()),
            name: if name.is_empty() { "Hike".into() } else { name },
            stretch,
            trail: file.trail.kept(),
        };
        let change = self.before(Say::NotKept, &hike.id);
        self.mine.insert(0, hike.clone());
        if q.room.is_some_and(|room| self.text().chars().count() > room) {
            self.mine.remove(0);
            r.say = Some(Say::NoRoom);
            return;
        }
        r.open = Some(hike.id.clone());
        self.store(change, r);
    }
    /// Another way round, another name, or gone.
    fn changed(&mut self, q: &Now, r: &mut Reply) {
        if let Some(id) = &q.did.delete {
            let change = self.before(Say::NotDeleted, id);
            self.mine.retain(|h| h.id != *id);
            if self.mine.len() < change.mine.len() {
                self.store(change, r);
                self.unsaved.remove(id);
                if self.open.as_ref() == Some(id) {
                    self.close();
                    r.open = Some(String::new());
                }
            }
        }
        let is_reversed = q.did.tap == Some(Tap::Reverse);
        let Some(mut hike) = self.shown.clone().filter(|_| is_reversed || q.did.rename.is_some()) else { return };
        let change = self.before(Say::NotSaved, &hike.id);
        if is_reversed {
            hike.reverse();
            self.count += 1;
            self.profile = self.profile.as_ref().map(Profile::reversed);
        }
        if let Some(new) = q.did.rename.clone().filter(|_| hike.is_own()) {
            let name = new.name.trim();
            (hike.name, hike.stretch) = (if name.is_empty() { hike.name } else { name.into() }, new.stretch.trim().into());
        }
        (self.shown, self.is_told) = (Some(hike.clone()), false);
        if is_reversed && self.measuring {
            self.ask_heights(r);
        }
        self.set_out();
        if let Some(own) = self.mine.iter_mut().find(|h| h.id == hike.id) {
            *own = hike;
            self.store(change, r);
        }
    }
    fn gpx(&self, id: &str) -> Option<Gpx> {
        let h = self.shown.iter().chain(&self.mine).find(|h| h.id == id)?;
        Some(Gpx { name: gpx::file_name(&h.name), text: gpx::write(&h.name, &h.stretch, &h.trail) })
    }

    // MARK: One hike

    fn close(&mut self) {
        (self.open, self.page, self.shown, self.profile) = (None, Page::None, None, None);
        (self.measuring, self.around) = (false, false);
    }
    fn show(&mut self, q: &Now, r: &mut Reply) {
        let is_again = q.did.tap == Some(Tap::Again) && self.page == Page::Lost;
        if q.show == self.open && !is_again {
            return;
        }
        self.close();
        let Some(id) = q.show.clone() else { return };
        self.open = Some(id.clone());
        if let Some(own) = self.mine.iter().find(|h| h.id == id) {
            return self.present(own.clone(), r);
        }
        self.page = Page::Lost;
        if let Some(route) = id.strip_prefix("s:").filter(|id| swisstopo::is_id(id)) {
            self.page = Page::Loading;
            self.ask(Want::Route(id.clone()), swisstopo::route(route, lang(q)), None, r);
        }
    }
    fn present(&mut self, hike: Kept, r: &mut Reply) {
        self.count += 1;
        (self.page, self.is_told) = (Page::Open, false);
        let own = hike.trail.own_heights();
        // (theirs is sent to nobody, not even for its heights)
        self.measuring = !hike.is_own() && !own.as_ref().is_some_and(|o| o.1);
        (self.profile, self.shown) = (own.map(|o| o.0), Some(hike));
        if self.measuring {
            self.ask_heights(r);
        }
        self.set_out();
    }
    fn ask_heights(&mut self, r: &mut Reply) {
        let Some(h) = &self.shown else { return };
        let (url, form) = swisstopo::heights(&h.trail);
        self.ask(Want::Heights(self.count), url, Some(form), r);
    }

    // MARK: The list

    fn look(&mut self, q: &Now, r: &mut Reply) {
        if !q.list || self.open.is_some() {
            self.due = None;
            if self.state != Found::Ready {
                self.look = None;
            }
            return;
        }
        let text = q.query.trim();
        let look = match &q.view {
            _ if !text.is_empty() => Look::Name(text.into(), lang(q).into()),
            Some(v) if v.zoom >= MIN_ZOOM => Look::View(v.bounds, lang(q).into()),
            _ => Look::Far,
        };
        let is_again = q.did.tap == Some(Tap::Again);
        if self.look.as_ref() != Some(&look) || is_again {
            let is_typing = matches!(look, Look::Name(..)) && !is_again;
            (self.state, self.due) = (Found::Looking, Some(q.now + if is_typing { TYPING_MS } else { 0. }));
            if look == Look::Far {
                (self.state, self.due, self.found) = (Found::Far, None, vec![]);
            }
            self.look = Some(look.clone());
        }
        if self.due.is_some_and(|t| q.now >= t) {
            self.due = None;
            let url = match &look {
                Look::Name(text, lang) => swisstopo::by_name(text, lang),
                Look::View(b, lang) => swisstopo::in_view(b, lang),
                Look::Far => return,
            };
            self.ask(Want::List(look), url, None, r);
        }
    }

    // MARK: On the way

    /// The trail of the hike shown. The walk along it goes on if it is the same one.
    fn set_out(&mut self) {
        let Some(h) = self.shown.as_ref().filter(|h| self.trek.as_ref().is_none_or(|t| t.of.trail != h.trail)) else {
            return;
        };
        let line: Vec<_> = h.trail.points.iter().zip(h.trail.walked()).map(|(p, km)| [p.ll[0], p.ll[1], km]).collect();
        let box_ = line.iter().fold([f64::INFINITY, f64::INFINITY, f64::NEG_INFINITY, f64::NEG_INFINITY], |b, p| {
            [b[0].min(p[0]), b[1].min(p[1]), b[2].max(p[0]), b[3].max(p[1])]
        });
        self.trek = Some(Trek { of: h.clone(), line, box_, walk: None });
        self.around = false;
    }
    fn walk(&mut self, q: &Now, r: &mut Reply) {
        let Some(trek) = self.trek.as_mut() else { return };
        if q.blind {
            (trek.walk, self.around) = (None, false);
        }
        let Some(hike) = self.shown.as_ref().filter(|_| !q.blind) else { return };
        let total = trek.line.last().map_or(0., |p| p[2]);
        let device = q.now - q.offset;
        if let Some(last) = q.did.fixes.last().filter(|f| device - f.t <= walk::UNSEEN) {
            self.around = Bounds(trek.box_).holds(last.ll, AROUND_M);
            // (where the gaps between its parts are is not known: nor is what is left)
            let is_known = !hike.trail.starts.is_empty() || hike.trail.gap <= total * 0.05;
            if is_known && total > 0. {
                for f in &q.did.fixes {
                    trek.walk = walk::follow(&trek.line, total, trek.walk.take(), *f);
                }
            }
        }
        r.around = self.around;
        let Some(walk) = &trek.walk else { return };
        let mut w = Walk::default();
        match walk.says(total, device) {
            Says::Nothing => return,
            Says::Waiting => {}
            Says::Somewhere(off) => (w.stage, w.off) = (if off { Stage::Off } else { Stage::Unsure }, off),
            Says::At { km, reverse, left, off } => {
                let length = hike.trail.km();
                let is_there = left < walk::THERE;
                (w.stage, w.off, w.reverse, w.at) =
                    (if is_there { Stage::Arrived } else { Stage::On }, off, reverse, Some(km));
                w.left = left * length / total;
                w.gone = length - w.left;
                if let Some(p) = &self.profile {
                    w.height = p.height(km);
                    w.ahead(p, q);
                }
            }
        }
        r.walk = Some(w);
    }

    fn tell(&mut self, q: &Now, r: &mut Reply) {
        r.page = self.page;
        let text = q.query.trim().to_lowercase();
        let rows = self.mine.iter().filter(|h| format!("{} {}", h.name, h.stretch).to_lowercase().contains(&text));
        let mine = rows.map(|h| Row { unsaved: self.unsaved.contains(&h.id), ..h.row() }).collect();
        let list = List { mine, found: self.found.clone(), state: self.state };
        if self.told.as_ref() != Some(&list) {
            (r.list, self.told) = (Some(list.clone()), Some(list));
        }
        if let Some(h) = self.shown.as_ref().filter(|_| !self.is_told) {
            self.is_told = true;
            let km = h.trail.km();
            let (up, down) = self.profile.as_ref().map_or((0, 0), |p| (p.up, p.down));
            r.hike = Some(Hike {
                id: h.id.clone(),
                name: h.name.clone(),
                stretch: h.stretch.clone(),
                sign: sign(&h.id),
                km,
                minutes: rounded(minutes(km, up, down)),
                parts: h.trail.parts().map(|p| p.iter().map(|p| p.ll).collect()).collect(),
                measuring: self.measuring,
                profile: self.profile.clone(),
            });
        }
        let due = self.due.map(|t| ((t - q.now) / 1000.).max(0.01));
        r.wait = due.or(r.walk.filter(|w| w.stage != Stage::Arrived).map(|_| AGAIN_S));
    }
}

impl Walk {
    /// Up, down and the time still ahead.
    fn ahead(&mut self, p: &Profile, q: &Now) {
        let Some(at) = self.at.filter(|_| q.speed > 0. && p.samples.len() > 1) else { return };
        let all = p.walked();
        let i = p.samples.partition_point(|s| s.km < at).clamp(1, all.len() - 1);
        let (a, b) = (p.samples[i - 1].km, p.samples[i].km);
        let t = if b > a { ((at - a) / (b - a)).clamp(0., 1.) } else { 1. };
        let here = all[i - 1] + (all[i] - all[i - 1]) * t;
        let (up, down) = if self.reverse {
            trail::climb(std::iter::once(here).chain(all[..i].iter().rev().copied()))
        } else {
            trail::climb(std::iter::once(here).chain(all[i..].iter().copied()))
        };
        let minutes = minutes(self.left, up, down) * USUAL_KMH / q.speed;
        (self.up, self.down, self.minutes) = (Some(up), Some(down), Some(rounded(minutes)));
        let there = ((q.now + minutes * 60_000.) / 300_000.).ceil() * 300_000.;
        self.arrival = (day::swiss(there as i64) == day::swiss(q.now as i64)).then_some(there);
    }
}

/// swisstopo's own languages; the names it has in no other.
fn lang(q: &Now) -> &str {
    ["de", "fr", "it", "rm"].into_iter().find(|l| *l == q.lang).unwrap_or("en")
}
