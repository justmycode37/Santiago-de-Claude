//! The stops they want to make on the way: which of them are behind them, what only they can say of it, and the other way that is planned when that is said.
use super::*;
use crate::timeline::{Asking, At, Followed, Passed, Via};
use crate::tracking::follow::onward::Start;

/// What they are asked something for.
#[derive(Clone)]
enum For {
    Offer(u64),
    Way(Want),
}
#[derive(Clone)]
pub(super) struct Talk {
    id: u32,
    what: For,
    /// They have been at so many of them, from the first.
    been: usize,
}
/// What they have just said or tapped. `accepted`: the offer they took with it.
pub(super) struct Spoken {
    pub(super) another: Option<Want>,
    pub(super) been: Option<Been>,
    pub(super) cancel: bool,
    pub(super) accepted: Option<u64>,
}
/// Another way, once it is known where it begins.
#[derive(Clone)]
pub(super) struct Wanted {
    want: Want,
    been: usize,
    pub(super) since: f64,
}

impl Session {
    pub(super) fn look_at(&self, rows: &mut Followed, now: f64, view: &View) {
        let sure = view.onward.sure;
        let at = At {
            step: sure.map(|p| p.i),
            km_in: sure.map_or(0., |p| p.km_in),
            here: view.position.filter(|_| sure.is_some()),
            moved_off: view.onward.moved_off,
        };
        let passed = self.found.iter().map(|f| Passed {
            got: f.at_end,
            moved: f.at_end.is_some() && f.mark.got.is_none(),
            seen: f.mark.seen,
            walk_s: f.mark.walk_s,
        });
        rows.at(now, at, passed);
    }

    /// Asks about each that only they can tell of, from the first up to one they have not been to. Then what they wanted goes on.
    pub(super) fn converse(&mut self, rows: &Followed, view: &View, now: f64, did: Spoken, out: &mut Reply) {
        let aboard = view.onward.start == Some(Start::Vehicle);
        let new = match (did.another, did.accepted) {
            (Some(want), _) => {
                let been = if want.vias.is_some() { want.behind.max(been(rows, view)) } else { 0 };
                Some((For::Way(want), been))
            }
            (None, Some(id)) => Some((For::Offer(id), 0)),
            _ => None,
        };
        if did.cancel || new.is_some() {
            (self.talk, self.another) = (None, None);
        }
        let mut talk = match (new, self.talk.take()) {
            (Some((what, been)), _) => Talk { id: 0, what, been },
            (None, Some(mut t)) => match did.been.filter(|b| b.id == t.id) {
                Some(b) if b.yes => {
                    t.been += 1;
                    t
                }
                Some(_) => return self.goes_on(t, now, out),
                None => return self.talk = Some(t).filter(|t| matches!(t.what, For::Way(_)) || self.watch.is_taken()),
            },
            (None, None) => return,
        };
        let is_in = |all: &[Via]| rows.vias.get(talk.been).is_some_and(|v| all.iter().any(|x| x.is_at(v)));
        let asking = match &talk.what {
            For::Offer(_) => Some(Asking { on_board: true, ..Default::default() }),
            For::Way(Want { vias: None, .. }) => Some(Asking { from_here: true, ..Default::default() }),
            // (one they take off needs no word. One they are at, and leave in, does: from so near the engine plans nothing through it)
            For::Way(Want { vias: Some(all), .. }) => {
                is_in(all).then_some(Asking { among: all.len() > 1, from_here: !aboard, ..Default::default() })
            }
        };
        if asking.and_then(|a| rows.see(talk.been, a)).is_some_and(|s| s.ask) {
            self.questions += 1;
            talk.id = self.questions;
            self.talk = Some(talk);
        } else {
            self.goes_on(talk, now, out);
        }
    }
    fn goes_on(&mut self, t: Talk, now: f64, out: &mut Reply) {
        match t.what {
            For::Way(want) => self.another = Some(Wanted { want, been: t.been, since: now }),
            For::Offer(id) => {
                self.been = t.been;
                let o = self.watch.apply(now, watch::Action::Refresh { id }, Default::default());
                self.watched(o, out);
            }
        }
    }
    pub(super) fn question(&self) -> Option<ViaAsked> {
        self.talk.as_ref().map(|t| ViaAsked { id: t.id, via: t.been })
    }

    /// The vias of a plan from on board another vehicle. Before they have said that they are in it, as it looks.
    pub(super) fn from_on_board(&self, rows: &Followed, view: &View, taking: bool) -> Vec<Stay> {
        ahead(rows, &Want::default(), if taking { self.been } else { been(rows, view) })
    }
    /// Another way from where they are. One that has not begun, and only goes by other vias, leaves from its start and when it did.
    pub(super) fn way(rows: &Followed, w: &Wanted, q: &Now, view: &View, begins: Option<f64>) -> Way {
        let onward = &view.onward;
        // (who only looks at a journey is not taken to be on it by the clock)
        let start = onward.start.filter(|_| !q.browsing || view.gps || onward.strayed.is_some());
        let waits = w.want.vias.is_some() && start != Some(Start::Vehicle);
        let leave = begins.filter(|&t| waits && q.now < t);
        let vias = ahead(rows, &w.want, w.been);
        Way { start: start.filter(|_| leave.is_none()), leave, vias, been: w.been }
    }
}

/// So many of them, from the first, they look done with by where they are.
pub(super) fn been(rows: &Followed, view: &View) -> usize {
    let asking = Asking { on_board: view.onward.start == Some(Start::Vehicle), ..Default::default() };
    let is_done = |&k: &usize| view.onward.sure.is_some() && rows.see(k, asking).is_some_and(|s| s.ask);
    (0..rows.vias.len()).take_while(is_done).count()
}
/// How long they still want to stay where they are (s).
pub(super) fn staying(rows: &Followed, on: Option<usize>) -> f64 {
    let Some(on) = on else { return 0. };
    let next = (0..rows.vias.len()).filter_map(|k| rows.see(k, Asking::default())).find(|s| !s.behind);
    next.filter(|s| s.at.is_some_and(|i| i <= on)).map_or(0., |s| s.remaining)
}
/// Those still to come, with what is left of a stay begun. One that looks done with, and they say it is not, has all of its stay.
fn ahead(rows: &Followed, want: &Want, been: usize) -> Vec<Stay> {
    let old = &rows.vias;
    let wanted = want.vias.as_ref().unwrap_or(old);
    let mut left: Vec<_> = (0..wanted.len()).collect();
    for gone in old.iter().take(been).skip(want.behind) {
        if let Some(k) = left.iter().position(|&n| wanted[n].is_at(gone)) {
            left.remove(k);
        }
    }
    let mut vias: Vec<_> = left.iter().map(|&n| Stay { n, stay_s: wanted[n].stay_s }).collect();
    if let Some(next) = vias.first_mut() {
        // (of two at one place the one in the same place of the journey)
        let is_same = |k: &usize| old.get(*k).is_some_and(|v| v.is_at(&wanted[next.n]));
        if let Some(k) = Some(been).into_iter().chain(0..old.len()).find(is_same) {
            next.stay_s = (next.stay_s - rows.stayed(k)).max(0.);
        }
    }
    vias
}
