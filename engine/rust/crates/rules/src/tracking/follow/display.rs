use super::{alerts::Exit, onward::Onward, *};

/// A call of a step of the journey.
#[derive(Clone, Copy, Debug, Serialize)]
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
pub(crate) struct StepCall {
    step: usize,
    call: usize,
}
#[derive(Clone, Debug, Serialize)]
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
pub(crate) struct StationFix {
    point: Place,
    accuracy: f64,
    speed: Option<f64>,
}
/// Where they are in the journey, and what is said of it.
#[derive(Clone, Serialize)]
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[serde(rename_all = "camelCase")]
pub(crate) struct View {
    pub(crate) station: Option<usize>,
    pub(crate) station_fix: Option<StationFix>,
    pub(crate) position: Option<Place>,
    pub(crate) camera_aboard: bool,
    pub(crate) leg_end: Option<f64>,
    pub(crate) due: bool,
    pub(crate) live: bool,
    #[serde(skip)]
    pub(crate) watch: bool,
    pub(crate) onward: Onward,
    pub(crate) exits: Vec<Exit>,
    pub(crate) i: usize,
    pub(crate) km_in: f64,
    /// `clock`: where the times alone have them, from the start of the journey on.
    pub(crate) progress: Option<Position>,
    pub(crate) clock: Option<travel::Timed>,
    pub(crate) share: f64,
    pub(crate) fraction: f64,
    pub(crate) below: bool,
    pub(crate) gps: bool,
    pub(crate) usable: bool,
    pub(crate) dot: Option<Place>,
    pub(crate) arrived: bool,
    pub(crate) ended: bool,
    pub(crate) upcoming: bool,
    /// The vehicle has moved off with them, which it has so far into its ride (km).
    pub(crate) boarded: bool,
    pub(crate) boarded_km: f64,
    pub(crate) aboard: bool,
    pub(crate) waiting: Option<usize>,
    pub(crate) ahead: Vec<StepCall>,
    pub(crate) get_off_next: bool,
    pub(crate) can_alert: bool,
    pub(crate) missed: Option<usize>,
    pub(crate) off: bool,
    pub(crate) notices: Vec<&'static str>,
}

impl Trip<'_> {
    fn waiting(&self, m: &Memory, t: Track) -> Option<usize> {
        if t.arrived || t.counts.off || t.missed.is_some() {
            return None;
        }
        let s = t.snap;
        let st = &self.input.steps[s.i];
        if self.ride(s.i) {
            return (self.input.vehicle.carried_on != Some(s.i)
                && !self.moved(m, s.i, s.km_in)
                && !st.through
                && (st.t0.is_some_and(|at| self.now() < at) || !st.measured || self.observed_staying()))
            .then_some(s.i);
        }
        let r = st.next.filter(|&i| self.ride(i) && !st.final_walk)?;
        if m.boarding.result.ride == Some(r) {
            return Some(r);
        }
        let near = if m.waiting.as_ref() == Some(&self.input.steps[r].key) { 50. } else { 30. };
        let l = &self.layout[s.i];
        ((l.length() - s.km_in).max(0.) * 1000. + t.aside < near
            && m.boarding.result.other != Some(r)
            && !self.station(s.i).is_some_and(|a| a.elsewhere)
            && l.changes_level(s.km_in) != Some(true))
        .then_some(r)
    }
    fn ahead(&self, i: usize, km: f64, gps: bool) -> Vec<StepCall> {
        let mut ahead = Vec::new();
        if !self.ride(i) {
            return ahead;
        }
        for (j, step) in self.input.steps.iter().enumerate().skip(i) {
            if j != i && !step.through {
                break;
            }
            let last = !self.input.steps.get(j + 1).is_some_and(|s| s.through);
            for (k, call) in step.calls.iter().enumerate() {
                if call.skipped || k == 0 && !(j == 0 && step.onboard && call.at.is_some_and(|at| at > self.now())) {
                    continue;
                }
                if j == i && k > 0 && !(last && k + 1 == step.calls.len()) {
                    let passed = self.layout[j].stops.get(k).is_some_and(|d| *d <= km + 0.03);
                    if if gps { passed } else { call.at.map_or(passed, |at| self.now() >= at) } {
                        continue;
                    }
                }
                ahead.push(StepCall { step: j, call: k });
            }
        }
        ahead
    }
    pub(super) fn display(&self, m: &mut Memory) -> View {
        let t = m.track;
        let active = t.filter(|t| !t.counts.off);
        let wait = t.and_then(|t| self.waiting(m, t));
        m.waiting = wait.map(|r| self.input.steps[r].key.clone());
        let mut clock = self.clock;
        if let Some(i) = m.passed.filter(|&i| i + 1 < self.layout.len() && clock.is_some_and(|c| c.i <= i)) {
            clock = Some(travel::Timed { i: i + 1, km_in: 0., ended: false });
        }
        let at = self.input.fix.map_or(0., |f| f.raw.t);
        if let Some(t) = t.filter(|t| self.ride(t.snap.i)) {
            let i = t.snap.i;
            let st = &self.input.steps[i];
            m.shown = Some(
                travel::Riding {
                    i,
                    at,
                    age: self.age(),
                    now: self.now(),
                    km_in: t.snap.km_in,
                    off: t.counts.off,
                    missed: t.missed.is_some(),
                    arrived: t.arrived,
                    t0: st.t0,
                    t1: st.t1,
                    length: self.layout[i].length(),
                    vehicle_km: st.vehicle_km,
                    previous: m.shown,
                }
                .shown(),
            );
        } else {
            m.shown = None;
        }
        let gps = active.is_some();
        let progress =
            active.map(|t| Position { i: t.snap.i, km_in: m.shown.map_or(t.snap.km_in, |r| r.km_in) }).or_else(|| {
                clock.map(|p| Position {
                    i: p.i,
                    km_in: p.km_in.max(self.layout[p.i].done()).min(self.layout[p.i].length()),
                })
            });
        let i = t.map(|t| t.snap.i).or_else(|| progress.map(|p| p.i)).unwrap_or(0);
        let l = &self.layout[i];
        let st = &self.input.steps[i];
        let km = t.filter(|t| t.counts.off).map_or_else(|| progress.map_or(0., |p| p.km_in), |t| t.snap.km_in);
        let arrived = m.permanent || t.is_some_and(|t| t.arrived);
        let off = t.is_some_and(|t| t.counts.off) || m.early.is_some();
        let missed = t.and_then(|t| t.missed).or_else(|| self.kept_missed(m));
        let start = self.input.steps.iter().find_map(|s| s.t0);
        let end = self.input.end.or_else(|| self.input.steps.iter().rev().find_map(|s| s.t1));
        let ended = t.is_none()
            && clock.is_some_and(|c| c.ended)
            && end.is_some_and(|at| self.now() > at)
            && !off
            && missed.is_none();
        let fraction = if l.length() > 0. {
            (km / l.length()).clamp(0., 1.)
        } else if st.t1.is_some_and(|at| self.now() >= at) {
            1.
        } else {
            0.
        };
        let share = if arrived || ended {
            1.
        } else if let Some((a, b)) = start.zip(end).filter(|(a, b)| b > a) {
            let time = st
                .t0
                .zip(st.t1)
                .filter(|_| gps)
                .map_or(self.now(), |(u, v)| u + (v - u) * if l.length() > 0. { fraction } else { 1. });
            ((time - a) / (b - a)).clamp(0., 1.)
        } else {
            0.
        };
        let boarded = m.shown.is_some_and(|p| p.boarded);
        let can_alert = !arrived && !ended && !off && missed.is_none();
        let boundary = self.input.steps.get(i + 1).is_some_and(|s| s.through && s.t0.is_some_and(|at| self.now() < at));
        let aboard = l.ride()
            && can_alert
            && (st.onboard && st.t1.is_some_and(|at| self.now() < at)
                || st.through
                || self.input.vehicle.carried_on == Some(i)
                || if gps {
                    boarded || (st.t0.is_some_and(|at| self.now() >= at) && self.moved(m, i, km))
                } else {
                    st.t0.is_some_and(|at| self.now() >= at) && (boundary || st.t1.is_some_and(|at| self.now() < at))
                });
        let ahead = if aboard || gps && wait.is_none() { self.ahead(i, km, gps) } else { vec![] };
        let mut notices = Vec::new();
        if !arrived && !ended {
            if off {
                notices.push("OFF_ROUTE");
            }
            if missed.is_some() {
                notices.push("MISSED");
            }
            let rest = &self.input.steps[i..];
            if rest.iter().any(|s| s.cancelled) {
                notices.push("CANCELLED");
            }
            if self.input.steps.iter().enumerate().skip(i).any(|(k, s)| {
                s.skip_to && !self.input.steps.get(k + 1).is_some_and(|s| s.through)
                    || s.skip_from && !s.through && !s.onboard && !m.riding.contains(&k)
            }) {
                notices.push("STOP_SKIPPED");
            }
            if rest.iter().any(|s| s.tight) {
                notices.push("CHANGE_TOO_TIGHT");
            }
        }
        let leg_end = if l.ride() {
            st.t1
        } else if st.eta.is_some() {
            st.eta
        } else if gps {
            st.walk_rate.map(|rate| self.now() + (l.length() - km).max(0.) * 1e6 * rate)
        } else {
            st.t0.zip(st.walk_ms).map(|(at, ms)| at + ms)
        };
        // A final reading from the train cannot pull a traveller back onto it
        // after the vehicle detector has observed their exit underground.
        let station = self.input.station.as_ref().and_then(|s| self.station(s.step)).map(|s| s.step);
        let before_exit = self.input.fix.zip(m.off_at).is_some_and(|(f, at)| f.raw.t < at);
        let left = m
            .passed
            .filter(|_| before_exit && self.age() > 15_000.)
            .and_then(|i| self.input.vehicle.off_place.or(self.input.steps[i].to));
        let dot = self.input.fix.and_then(|f| {
            if let Some(k) = m.passed.filter(|_| left.is_some()) {
                let walked = station == Some(k + 1) || i > k + 1 || i == k + 1 && km > 0.01;
                if !walked {
                    return left;
                }
            }
            let snap = active.is_some_and(|t| {
                !t.arrived
                    && (!l.ride()
                        && st.routed
                        && !t.snap.guess
                        && (left.is_some() || station == Some(i) || t.snap.d <= f.acc.clamp(12., 50.))
                        || boarded && t.snap.d <= (f.acc * 1.5).clamp(30., 120.))
            });
            snap.then(|| l.at(km)).flatten().or(left).or(Some(f.point))
        });
        let station_fix = self.input.fix.and_then(|f| {
            let speed = if before_exit || self.age() > 10_000. { None } else { f.raw.speed };
            let point = if before_exit { dot.unwrap_or(f.point) } else { f.point };
            let acc = if before_exit { f.raw.acc.max(50.) } else { f.raw.acc };
            (speed.unwrap_or_default() < 4.).then_some(StationFix { point, accuracy: acc, speed })
        });
        let position = if self.usable(m) || left.is_some() { dot } else { l.at(km) };
        let upcoming = !gps && !aboard && !arrived && start.is_some_and(|at| self.now() < at - 60_000.);
        let exit = aboard
            && ahead.len() == 1
            && !boundary
            && !st.cancelled
            && !st.skip_to
            && !self.input.steps.get(i + 1).is_some_and(|s| s.through);
        let exits = self.exits(m);
        let due = exit
            && st.t1.map_or(gps, |at| {
                const LEAD_MS: f64 = 120_000.;
                let Some(x) = exits.iter().find(|x| x.i == i) else {
                    return false;
                };
                if x.before {
                    return false;
                }
                if x.measured {
                    (self.now() < at || gps && !x.at_end) && x.remaining.is_some_and(|ms| ms <= LEAD_MS)
                } else {
                    let until = at.max(x.comes_at.unwrap_or(at));
                    (self.now() < until || gps && !x.at_end) && until - self.now() <= LEAD_MS
                }
            });
        let scanning =
            aboard && (gps || st.onboard || st.through || st.t0.is_some_and(|at| self.now() > at + 120_000.));
        View {
            station,
            station_fix,
            position,
            camera_aboard: scanning,
            leg_end,
            due,
            live: self.live,
            watch: self.live
                && self.usable(m)
                && !t.is_some_and(|t| t.arrived)
                && (!self.input.starts_elsewhere || t.is_some_and(|t| t.counts.on_route)),
            onward: self.onward(m, progress),
            exits,
            i,
            km_in: km,
            progress,
            clock,
            share,
            fraction: if arrived || ended { 1. } else { fraction },
            below: t.is_some_and(|t| self.below(t)),
            gps,
            usable: self.usable(m),
            dot,
            arrived,
            ended,
            upcoming,
            boarded,
            boarded_km: self.threshold(m, i),
            aboard,
            waiting: wait,
            ahead,
            get_off_next: exit,
            can_alert,
            missed,
            off,
            notices,
        }
    }
}
