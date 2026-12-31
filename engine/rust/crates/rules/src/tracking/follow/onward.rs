//! Determine where a new local journey can start. A clock estimate across
//! signal loss is plausible only if earlier legs could have been made.
//! `start` names the one to take. The host turns it into a place or a vehicle.
use super::*;
impl Trip<'_> {
    pub(super) fn onward(&self, m: &Memory, progress: Option<Position>) -> Value {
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
                last = possible.then_some((i, r.calls.iter().rposition(|c| !c.skipped)));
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
            let Some((leg, calls)) = r.sequences.iter().enumerate().rev().find(|(_, c)| c.iter().any(|&(_, j)| j <= k))
            else {
                continue;
            };
            let before = calls.iter().filter(|(_, j)| *j <= k).max_by_key(|(seq, _)| *seq);
            let after = calls
                .iter()
                .filter(|(_, j)| *j > k && r.calls.get(*j).is_some_and(|c| !c.skipped))
                .min_by_key(|(seq, _)| *seq);
            if let Some(((a, _), (b, _))) = before.zip(after) {
                aboard = Some(json!({"step":i,"leg":leg,"stop":k,"lastSeq":a,"nextSeq":b,"runs":runs}));
            }
        }
        let sure = m.track.filter(|_| usable).map(|t| {
            if t.counts.off || t.counts.off_count > 0 {
                t.last_on.unwrap_or(Position { i: 0, km_in: 0. })
            } else {
                t.snap.into()
            }
        });
        let restart = m.strayed.or(m.last_on_way).filter(|_| !usable && last.is_none());
        let runs = aboard.as_ref().is_some_and(|a| a["runs"] == true);
        let start = if runs {
            Some("vehicle")
        } else if usable {
            Some("position")
        } else if last.is_some() {
            Some("stop")
        } else {
            restart.map(|_| "restart")
        };
        json!({"start":start,"aboard":aboard,"last":last,"sure":sure,"restart":restart,"strayed":m.strayed})
    }
}
