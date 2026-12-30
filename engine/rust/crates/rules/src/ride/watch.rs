//! A journey's alternative-ride session. The host retains the (potentially large)
//! candidate and journey payloads. Only matching tickets can publish or take one.
//! Hosts send observations and answers, then carry out `look`, `plan`, `replace`,
//! `refresh` and `switch`. An offer they hold is shown only while `offer` names it.
//! Times in milliseconds, positions in GeoJSON order.
use super::*;
use std::collections::{BTreeMap, BTreeSet};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Event {
    state: Option<String>,
    #[serde(flatten)]
    action: Action,
}

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase", rename_all_fields = "camelCase")]
enum Action {
    Observe {
        #[serde(default)]
        direct: bool,
        active: bool,
        available: bool,
        rides: Vec<Ride>,
        #[serde(default)]
        runs: Vec<Run>,
        since: Option<f64>,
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
        #[serde(default)]
        down: bool,
    },
    Tick,
    Dismiss {
        key: String,
    },
    // The rider accepts. Hosts that must ask something first send `refresh` after it.
    // An abandoned question then leaves the session watching as before.
    Take {
        id: u64,
    },
    Refresh {
        id: u64,
    },
    // Another choice supersedes a plan that is still being made.
    Cancel,
    // The host stopped all of its work, lookups included.
    Suspend,
    Routing,
    Clock,
    Replan,
    Equivalent {
        rides: Vec<Ride>,
        run: Run,
        last: Option<i32>,
        next: Option<i32>,
    },
}

#[derive(Deserialize)]
struct Ride {
    keys: Vec<String>,
    exit: i32,
    #[serde(default)]
    continues: bool,
    #[serde(default)]
    got: bool,
    line: Option<String>,
    #[serde(default)]
    stations: Vec<String>,
}

#[derive(Deserialize)]
struct Run {
    key: String,
    line: String,
    #[serde(default)]
    cancelled: bool,
    calls: Vec<Call>,
}

#[derive(Deserialize)]
struct Call {
    station: String,
    seq: i32,
}
impl Run {
    fn equivalent(&self, rides: &[Ride], last: Option<i32>, next: Option<i32>) -> Option<(usize, usize)> {
        if self.cancelled || rides.iter().any(|r| r.keys.contains(&self.key)) {
            return None;
        }
        rides.iter().enumerate().find_map(|(i, r)| {
            let n = r.stations.len();
            if r.got
                || r.keys.len() != 1
                || r.continues
                || r.line.as_ref() != Some(&self.line)
                || n < 2
                || r.stations.iter().any(String::is_empty)
            {
                return None;
            }
            let a = self.calls.windows(n).position(|calls| calls.iter().map(|c| &c.station).eq(&r.stations))?;
            if let Some(last) = last {
                if last < self.calls[a].seq || next? > self.calls[a + n - 1].seq {
                    return None;
                }
            }
            Some((i, a))
        })
    }
}

#[derive(Deserialize)]
pub(super) struct Way {
    arrival: f64,
    exit: Option<i32>,
    #[serde(default)]
    through: bool,
    from: Option<Point>,
    #[serde(default)]
    onward: Vec<Point>,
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
            || self.from.is_none_or(|p| !self.onward.iter().any(|&q| line::distance(p, q) < 200.))
    }
}

#[derive(Serialize, Deserialize)]
struct Request {
    id: u64,
    key: String,
    next: Option<i32>,
    planned: bool,
}

#[derive(Default, Serialize, Deserialize)]
struct State {
    revision: u64,
    // Hosts that install a cached plan keep it for 90s. Others refresh on acceptance.
    direct: bool,
    last: Option<f64>,
    seen: Option<Seen>,
    none: Option<f64>,
    other: bool,
    dismissed: BTreeSet<String>,
    failed: BTreeMap<String, f64>,
    taken: Option<String>,
    pending: Option<Request>,
    offer: Option<Request>,
    accepted: Option<Request>,
    held: f64,
    taking: bool,
    look: Option<u64>,
    next_look: f64,
    idle: u8,
    looked: bool,
    hit: bool,
}

#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
struct Output<'a> {
    state: String,
    look: Option<Value>,
    plan: Option<u64>,
    replace: Option<(usize, usize)>,
    decision: Option<Decision<'a>>,
    held_at: Option<f64>,
    taken: Option<String>,
    offer: Option<u64>,
    refresh: Option<u64>,
    switch: bool,
    rejected: bool,
    accepted: bool,
    hit: bool,
    other: bool,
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
    fn cancel(&mut self) {
        self.pending = None;
        self.accepted = None;
        self.taking = false;
    }
    fn observe<'a>(
        &mut self,
        q: &'a mut Question,
        rides: &[Ride],
        runs: &[Run],
        available: bool,
        since: Option<f64>,
        o: &mut Output<'a>,
    ) {
        let now = q.now;
        let fixes = &mut q.fixes;
        fixes.retain(|f| f.t <= now + 5000. && since.is_none_or(|t| f.t >= t));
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
        o.decision = Some(d);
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
        if matches!(d, Decision::Unsure) {
            o.hit = true;
        }
        if let Decision::Ride { r#match: m, .. } = d {
            let allowed = !self.blocked(m.key, now);
            o.hit = allowed;
            if let Some(r) = &mut self.offer {
                if r.key == m.key {
                    self.held = now;
                    r.next = m.next_seq;
                } else {
                    self.offer = None
                }
            }
            if !self.taking && self.seen.as_ref().is_some_and(|s| s.n >= 2) {
                let mine = rides.iter().find(|r| r.keys.iter().any(|k| k == m.key));
                let same = runs
                    .iter()
                    .find(|t| t.key == m.key)
                    .and_then(|t| t.equivalent(rides, Some(m.last_seq), m.next_seq));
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
                        next: m.next_seq,
                        planned: mine.is_some() || same.is_some(),
                    });
                    o.plan = Some(id);
                }
            }
        }
        if available
            && self.offer.is_none()
            && self.look.is_none()
            && now >= self.next_look
            && o.plan.is_none()
            && o.replace.is_none()
        {
            if self.looked {
                self.idle = if self.hit { 0 } else { (self.idle + 1).min(2) };
            }
            // This fix counts towards the next interval.
            self.hit = false;
            self.look = Some(self.ticket());
            o.look = Some(
                json!({"id":self.look,"center":z.ll,"heading":heading(win),"half":(movement.speed*120.).clamp(900.,3000.)}),
            );
        }
        self.hit |= o.hit;
    }
}
impl Event {
    pub(super) fn apply(self, mut q: Question) -> Value {
        let mut s: State = match self.state {
            Some(raw) => match serde_json::from_str(&raw) {
                Ok(s) => s,
                Err(_) => return Value::Null,
            },
            None => State::default(),
        };
        let now = q.now;
        let mut o = Output::default();
        s.failed.retain(|_, until| *until > now);
        let lifetime = if s.direct { 90_000. } else { 60_000. };
        if now > 0. && !(0. ..=lifetime).contains(&(now - s.held)) {
            s.offer = None
        }
        match self.action {
            Action::Observe { direct, active, available, rides, runs, since } => {
                s.direct = direct;
                if active {
                    s.observe(&mut q, &rides, &runs, available, since, &mut o)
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
            Action::Dismiss { key } => {
                s.dismissed.insert(key);
                s.offer = None;
            }
            Action::Take { id } if s.offer.as_ref().is_some_and(|p| p.id == id) => {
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
                o.refresh = Some(p.id);
                s.pending = Some(p);
                s.taking = true;
                s.seen = None;
                s.offer = None;
            }
            Action::Cancel => s.cancel(),
            Action::Suspend => {
                s.cancel();
                s.look = None;
            }
            Action::Routing => {
                s.cancel();
                s.offer = None;
                s.failed.clear();
            }
            // Old timestamps mean nothing on a new clock. The vehicles declined stay so.
            Action::Clock => {
                s = State { revision: s.revision, direct: s.direct, dismissed: s.dismissed, ..State::default() }
            }
            Action::Replan => {
                s = State {
                    revision: s.revision,
                    direct: s.direct,
                    last: s.last,
                    next_look: s.next_look,
                    idle: s.idle,
                    dismissed: s.dismissed,
                    failed: s.failed,
                    ..State::default()
                }
            }
            Action::Equivalent { rides, run, last, next } => o.replace = run.equivalent(&rides, last, next),
            _ => {}
        }
        o.held_at = s.offer.as_ref().map(|_| s.held);
        o.offer = s.offer.as_ref().map(|r| r.id);
        o.other = s.other;
        o.taken = s.taken.clone();
        o.state = serde_json::to_string(&s).unwrap();
        crate::json(o)
    }
}
