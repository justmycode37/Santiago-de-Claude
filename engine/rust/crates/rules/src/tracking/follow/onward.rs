//! Determine where a new local journey can start. A clock estimate across
//! signal loss is plausible only if earlier legs could have been made.
//! `start` names the one to take. The host turns it into a place or a vehicle.
use super::*;

#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[serde(rename_all = "camelCase")]
pub(crate) enum Start {
    Vehicle,
    Position,
    Stop,
    Restart,
}
#[derive(Clone, Copy, Debug, Serialize)]
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
pub(crate) struct LastStop {
    step: usize,
    /// None: every one of them is skipped.
    call: Option<usize>,
}
#[derive(Clone, Debug, Serialize)]
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[serde(rename_all = "camelCase")]
pub(crate) struct Aboard {
    pub(crate) step: usize,
    /// The vehicle, the call of the step it was at last, and the numbers of its stops before and after.
    pub(crate) key: String,
    pub(crate) stop: usize,
    pub(crate) last_seq: i32,
    pub(crate) next_seq: i32,
    pub(crate) runs: bool,
}
#[derive(Clone, Debug, Serialize)]
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
pub(crate) struct Onward {
    pub(crate) start: Option<Start>,
    pub(crate) aboard: Option<Aboard>,
    pub(crate) last: Option<LastStop>,
    pub(crate) sure: Option<Position>,
    /// That is in a vehicle which has moved off.
    #[serde(skip)]
    pub(crate) moved_off: bool,
    pub(crate) restart: Option<Reading>,
    pub(crate) strayed: Option<Reading>,
}

impl Trip<'_> {
    pub(super) fn onward(&self, m: &Memory, progress: Option<Position>) -> Onward {
        let active = m.track.filter(|t| !t.counts.off);
        let precise = self.input.fix.is_some_and(|f| f.raw.acc <= 150.);
        let usable = self.usable(m);
        let blocked = active.is_none()
            && usable
            && (precise || self.input.starts_elsewhere && !m.track.is_some_and(|t| t.counts.on_route));
        let mut connected = m.strayed.is_none();
        let mut last = None;
        let mut aboard = None;
        for (i, r) in self.input.steps.iter().enumerate().filter(|(i, _)| self.ride(*i)) {
            let seen = m.riding.contains(&i) || r.onboard;
            let runs = !r.cancelled && (!r.skip_from || seen || r.through);
            if !runs && !seen {
                connected = false
            }
            if let Some(at) = m.strayed {
                if let Some((t, p)) = r.t0.zip(r.from).filter(|(t, _)| runs && *t > at.t) {
                    let reach = at.acc + self.input.pace.unwrap_or(4.7 / 3.6) * ((t - at.t) / 1000. + 60.);
                    connected |= dist_m(at.ll, p) <= reach;
                }
            } else {
                connected |= seen;
            }
            let possible = connected && runs;
            if !usable && r.t0.is_some_and(|t| t <= self.now()) && (possible || seen) {
                let call = r.calls.iter().rposition(|c| !c.skipped);
                last = possible.then_some(LastStop { step: i, call });
            }
            let Some(p) =
                progress.filter(|p| p.i == i && !blocked && !r.got && (active.is_some() && precise || possible))
            else {
                continue;
            };
            if !active.map_or_else(
                || r.t1.is_some_and(|at| self.now() < at),
                |t| t.missed.is_none() && !t.arrived && (r.onboard || r.through || self.moved(m, i, t.snap.km_in)),
            ) {
                continue;
            }
            let k = self.layout[i].stops.iter().rposition(|d| *d <= p.km_in + 0.03).unwrap_or(0);
            let Some(leg) = r.legs.iter().rev().find(|l| l.stops.iter().any(|s| s.call <= k)) else { continue };
            let before = leg.stops.iter().filter(|s| s.call <= k).map(|s| s.seq).max();
            let after = leg.stops.iter().filter(|s| s.call > k && r.calls.get(s.call).is_some_and(|c| !c.skipped));
            if let Some((last_seq, next_seq)) = before.zip(after.map(|s| s.seq).min()) {
                aboard = Some(Aboard { step: i, key: leg.key.clone(), stop: k, last_seq, next_seq, runs });
            }
        }
        let sure: Option<Position> = m.track.filter(|_| usable).map(|t| {
            if t.counts.off || t.counts.off_count > 0 {
                t.last_on.unwrap_or(Position { i: 0, km_in: 0. })
            } else {
                t.snap.into()
            }
        });
        let restart = m.strayed.or(m.last_on_way).filter(|_| !usable && last.is_none());
        let runs = aboard.as_ref().is_some_and(|a| a.runs);
        let start = if runs {
            Some(Start::Vehicle)
        } else if usable {
            Some(Start::Position)
        } else if last.is_some() {
            Some(Start::Stop)
        } else {
            restart.map(|_| Start::Restart)
        };
        let moved_off = sure.is_some_and(|p| self.ride(p.i) && self.moved(m, p.i, p.km_in));
        Onward { start, aboard, last, sure, moved_off, restart, strayed: m.strayed }
    }
}
