//! A journey's alternative-ride session. `follow` sends it what the fixes and the engine say, and carries on what it wants.
//! Only matching tickets can publish or take an offer.
//! Times in milliseconds, positions in GeoJSON order.
use super::*;
use crate::geo::{dist_m, Place};
use crate::timeline::same_stops;
use std::collections::{BTreeMap, BTreeSet};

/// The rides of the journey and what is near, as `observe` looks at them.
#[derive(Default)]
#[cfg_attr(test, derive(Deserialize))]
pub(crate) struct Around {
    pub(crate) fixes: Vec<Fix>,
    #[cfg_attr(test, serde(default))]
    pub(crate) cands: Vec<Candidate>,
    #[cfg_attr(test, serde(default))]
    pub(crate) crowded: bool,
}

#[cfg_attr(test, derive(Deserialize), serde(tag = "kind", rename_all = "camelCase", rename_all_fields = "camelCase"))]
pub(crate) enum Action {
    Observe {
        #[cfg_attr(test, serde(default))]
        direct: bool,
        active: bool,
        available: bool,
        rides: Vec<Ride>,
    },
    Looked {
        id: u64,
        ok: bool,
    },
    Planned {
        id: u64,
        active: bool,
        end: Option<f64>,
        way: Option<Way>,
        #[cfg_attr(test, serde(default))]
        down: bool,
    },
    /// The trip offered is not at hand any more: it is looked for again at once.
    Missing {
        id: u64,
    },
    Dismiss,
    // The rider accepts. Hosts that must ask something first send `refresh` after it.
    // An abandoned question then leaves the session watching as before.
    // `way`: it was planned again since it was offered. One that is not sensible is rejected, and the offer stays.
    Take {
        id: u64,
        end: Option<f64>,
        way: Option<Way>,
    },
    Refresh {
        id: u64,
    },
    // Another choice supersedes a plan that is still being made.
    Cancel,
    // The host stopped its lookups and plans, out of sight or without a service.
    // What the rider accepted is theirs to end, with `cancel`.
    Suspend,
    Routing,
    Clock,
    Replan,
}

#[cfg_attr(test, derive(Deserialize))]
pub(crate) struct Ride {
    pub(crate) keys: Vec<String>,
    pub(crate) exit: i32,
    #[cfg_attr(test, serde(default))]
    pub(crate) continues: bool,
    #[cfg_attr(test, serde(default))]
    pub(crate) got: bool,
    pub(crate) line: Option<String>,
    #[cfg_attr(test, serde(default))]
    pub(crate) stations: Vec<String>,
}

impl Candidate {
    /// The ride it serves in place of the vehicle planned, and where in its stops that one begins.
    fn equivalent(&self, rides: &[Ride], last: i32, next: Option<i32>) -> Option<(usize, usize)> {
        if rides.iter().any(|r| r.keys.contains(&self.key)) {
            return None;
        }
        rides.iter().enumerate().find_map(|(i, r)| {
            if r.got || r.keys.len() != 1 || r.continues || r.line.as_ref() != Some(&self.line) {
                return None;
            }
            let trip: Vec<_> = self.stops.iter().map(|c| &c.station).collect();
            let a = same_stops(&r.stations.iter().collect::<Vec<_>>(), &trip)?;
            (last >= self.stops[a].seq && next? <= self.stops[a + r.stations.len() - 1].seq).then_some((i, a))
        })
    }
}

/// The way on from an offered vehicle, as it was planned: when it arrives (ms), the number of the stop where they get off the vehicle, whether they stay
/// on it under another number, where it was planned from, and the stops of the ride after it.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub(crate) struct Way {
    arrival: f64,
    exit: Option<i32>,
    #[serde(default)]
    through: bool,
    from: Option<Place>,
    #[serde(default)]
    onward: Vec<Place>,
}

impl Way {
    pub(super) fn sensible(&self, now: f64, end: Option<f64>, planned: bool, next: Option<i32>) -> bool {
        let Some(exit) = self.exit else { return false };
        if self.arrival > end.unwrap_or(now).max(now) + 1_800_000. {
            return false;
        }
        // Backtracking is appropriate after travelling past the intended exit.
        planned
            || self.through
            || next.is_some_and(|n| exit > n)
            || self.from.is_none_or(|p| !self.onward.iter().any(|&q| dist_m(p, q) < 200.))
    }
}

#[derive(Clone)]
pub(crate) struct Request {
    pub(crate) id: u64,
    pub(crate) key: String,
    /// The stop it has passed last and the next one, as last seen.
    pub(crate) last: i32,
    pub(crate) next: Option<i32>,
    planned: bool,
}

#[derive(Clone, Default)]
pub(crate) struct State {
    revision: u64,
    // Hosts that install a cached plan keep it for 90s. Others refresh on acceptance.
    direct: bool,
    last: Option<f64>,
    seen: Option<Seen>,
    none: Option<f64>,
    pub(crate) other: bool,
    dismissed: BTreeSet<String>,
    failed: BTreeMap<String, f64>,
    pub(crate) taken: Option<String>,
    pub(crate) pending: Option<Request>,
    pub(crate) offer: Option<Request>,
    pub(crate) accepted: Option<Request>,
    held: f64,
    pub(crate) taking: bool,
    look: Option<u64>,
    next_look: f64,
    idle: u8,
    looked: bool,
    hit: bool,
}

#[cfg_attr(test, derive(Serialize))]
pub(crate) struct Look {
    pub(crate) id: u64,
    pub(crate) center: Point,
    pub(crate) heading: Option<f64>,
    pub(crate) half: f64,
}

/// What is to be done now. What is offered, asked for or accepted stands in the state.
#[derive(Default)]
pub(crate) struct Output {
    pub(crate) look: Option<Look>,
    /// The pending request is to be planned.
    pub(crate) plan: bool,
    pub(crate) replace: Option<(usize, usize)>,
    pub(crate) switch: bool,
    pub(crate) rejected: bool,
    pub(crate) accepted: bool,
    #[cfg(test)]
    pub(super) decision: Option<Value>,
}
impl State {
    fn ticket(&mut self) -> u64 {
        self.revision += 1;
        self.revision
    }
    fn blocked(&self, key: &str, now: f64) -> bool {
        self.dismissed.contains(key) || self.failed.get(key).is_some_and(|&t| t > now)
    }
    // A tunnel must not lose the plan of an offer the rider has already accepted.
    fn end_observation(&mut self) {
        self.seen = None;
        self.none = None;
        self.other = false;
        self.offer = None;
        if !self.taking {
            self.pending = None;
        }
    }
    pub(crate) fn cancel(&mut self) {
        self.pending = None;
        self.accepted = None;
        self.taking = false;
    }
    fn observe(&mut self, now: f64, q: &mut Around, rides: &[Ride], available: bool, o: &mut Output) {
        let fixes = &mut q.fixes;
        fixes.retain(|f| f.t <= now + 5000.);
        fixes.sort_by(|a, b| a.t.total_cmp(&b.t));
        let win = recent(fixes, now);
        let Some(movement) = motion(win, now) else {
            self.seen = None;
            self.none = None;
            self.other = false;
            return;
        };
        let z = win.last().unwrap();
        if self.last.is_some_and(|at| z.t <= at || self.direct && z.t - at < 5000.) {
            return;
        }
        self.last = Some(z.t);
        // A through ride can change trip ID. Never suggest changing to its continuation.
        for c in q.cands.iter_mut().filter(|c| !c.planned) {
            if rides.iter().any(|r| r.keys.contains(&c.key) && (r.continues || r.keys.len() > 1)) {
                c.path.clear();
            }
        }
        let (local, d) = detect(&q.cands, win, now, q.crowded);
        #[cfg(test)]
        {
            o.decision = Some(json!(d));
        }
        self.seen = d.confirm(self.seen.take(), z.t);
        if let Decision::None = d {
            self.other = now - *self.none.get_or_insert(now) >= 20_000.;
        } else if !matches!(d, Decision::Unsure) {
            self.none = None;
            self.other = false;
        }
        // Once the rider explicitly asks for a refresh, only the matching
        // response, cancellation or the end of following can settle it.
        if !self.taking {
            let key = match d {
                Decision::Planned { key, strong: true, .. } => Some(key),
                Decision::Ride { r#match: m, .. } => Some(m.key),
                _ => None,
            };
            if key.is_some_and(|k| self.pending.as_ref().is_some_and(|p| p.key != k)) {
                self.pending = None;
            }
        }
        if let Decision::Planned { key, strong: true, .. } = local {
            if self.taken.as_deref() == Some(key) && self.offer.as_ref().is_some_and(|r| r.key == key) {
                self.held = now;
            } else {
                self.offer = None
            }
            return;
        }
        if self.direct && matches!(d, Decision::Planned { .. }) {
            self.offer = None;
        }
        let mut hit = matches!(d, Decision::Unsure);
        if let Decision::Ride { index, r#match: m } = d {
            let allowed = !self.blocked(m.key, now);
            hit = allowed;
            if let Some(r) = &mut self.offer {
                if r.key == m.key {
                    self.held = now;
                    (r.last, r.next) = (m.last_seq, m.next_seq);
                } else {
                    self.offer = None
                }
            }
            if !self.taking && self.seen.as_ref().is_some_and(|s| s.n >= 2) {
                let mine = rides.iter().find(|r| r.keys.iter().any(|k| k == m.key));
                let same = q.cands[index].equivalent(rides, m.last_seq, m.next_seq);
                if let Some((i, _)) = same {
                    self.taken = Some(m.key.into());
                    self.offer = None;
                    self.seen = None;
                    self.pending = None;
                    o.replace = same;
                    if i + 1 == rides.len() {
                        return;
                    }
                }
                if allowed
                    && self.offer.is_none()
                    && self.pending.is_none()
                    && mine.is_none_or(|r| m.last_seq >= r.exit && m.next_seq.is_some())
                {
                    if same.is_none() && self.taken.as_deref() == Some(m.key) {
                        self.taken = None
                    }
                    let id = self.ticket();
                    self.pending = Some(Request {
                        id,
                        key: m.key.into(),
                        last: m.last_seq,
                        next: m.next_seq,
                        planned: mine.is_some() || same.is_some(),
                    });
                    o.plan = true;
                }
            }
        }
        if available
            && self.offer.is_none()
            && self.look.is_none()
            && now >= self.next_look
            && !o.plan
            && o.replace.is_none()
        {
            if self.looked {
                self.idle = if self.hit { 0 } else { (self.idle + 1).min(2) };
            }
            // This fix counts towards the next interval.
            self.hit = false;
            let id = self.ticket();
            self.look = Some(id);
            let half = (movement.speed * 120.).clamp(900., 3000.);
            o.look = Some(Look { id, center: z.ll, heading: heading(win), half });
        }
        self.hit |= hit;
    }
}
impl State {
    pub(crate) fn apply(&mut self, now: f64, action: Action, mut q: Around) -> Output {
        let s = self;
        let mut o = Output::default();
        s.failed.retain(|_, until| *until > now);
        let lifetime = if s.direct { 90_000. } else { 60_000. };
        if now > 0. && !(0. ..=lifetime).contains(&(now - s.held)) {
            s.offer = None
        }
        match action {
            Action::Observe { direct, active, available, rides } => {
                s.direct = direct;
                if active {
                    s.observe(now, &mut q, &rides, available, &mut o)
                } else {
                    s.end_observation()
                }
            }
            Action::Looked { id, ok } if s.look == Some(id) => {
                s.look = None;
                s.looked = ok;
                s.next_look = now + if ok { 20_000. * (1. + f64::from(s.idle)) } else { 30_000. };
                o.accepted = true;
            }
            Action::Planned { id, active, end, way, down } if s.pending.as_ref().is_some_and(|p| p.id == id) => {
                let p = s.pending.take().unwrap();
                let taking = std::mem::take(&mut s.taking);
                let own = s.taken.as_ref() == Some(&p.key);
                let sensible = way.as_ref().is_some_and(|w| w.sensible(now, end, p.planned, p.next));
                if (active || taking) && !s.dismissed.contains(&p.key) {
                    if taking {
                        o.switch = sensible;
                        o.rejected = !sensible
                    } else if !sensible {
                        if !own {
                            s.failed.insert(p.key, now + if down { 30_000. } else { 120_000. });
                        }
                    } else {
                        let relevant = if own {
                            way.is_some_and(|w| end.is_some_and(|t| w.arrival <= t - 60_000.))
                        } else {
                            s.seen.as_ref().is_some_and(|v| v.key == p.key)
                                && s.last.is_some_and(|t| (-5000. ..=20_000.).contains(&(now - t)))
                        };
                        if relevant {
                            s.offer = Some(p);
                            s.held = now;
                        }
                    }
                }
            }
            Action::Missing { id } if s.pending.as_ref().is_some_and(|p| p.id == id) => {
                (s.pending, s.seen, s.look) = (None, None, None);
                (s.next_look, s.taking) = (now, false);
            }
            Action::Dismiss => s.dismissed.extend(s.offer.take().map(|o| o.key)),
            Action::Take { id, end, way: Some(way) }
                if s.offer.as_ref().is_some_and(|p| p.id == id && !way.sensible(now, end, p.planned, p.next)) =>
            {
                o.rejected = true;
            }
            Action::Take { id, .. } if s.offer.as_ref().is_some_and(|p| p.id == id) => {
                s.accepted = s.offer.take();
                s.seen = None;
                o.accepted = true;
                if s.direct {
                    s.accepted = None;
                    o.switch = true;
                }
            }
            Action::Refresh { id } if s.accepted.as_ref().is_some_and(|p| p.id == id) => {
                let mut p = s.accepted.take().unwrap();
                p.id = s.ticket();
                o.plan = true;
                s.pending = Some(p);
                s.taking = true;
                s.seen = None;
                s.offer = None;
            }
            Action::Cancel => s.cancel(),
            Action::Suspend => {
                if !s.taking {
                    s.pending = None;
                }
                s.look = None;
            }
            Action::Routing => {
                s.cancel();
                s.offer = None;
                s.failed.clear();
            }
            // Old timestamps mean nothing on a new clock. The vehicles declined stay so.
            Action::Clock => {
                *s = State {
                    revision: s.revision,
                    direct: s.direct,
                    dismissed: std::mem::take(&mut s.dismissed),
                    ..State::default()
                }
            }
            Action::Replan => {
                *s = State {
                    revision: s.revision,
                    direct: s.direct,
                    last: s.last,
                    next_look: s.next_look,
                    idle: s.idle,
                    dismissed: std::mem::take(&mut s.dismissed),
                    failed: std::mem::take(&mut s.failed),
                    ..State::default()
                }
            }
            _ => {}
        }
        o
    }
}
