use super::platforms::{point, project};
use super::*;
use crate::{geo::off_segment, guidance};

impl Step {
    fn levels(&self) -> Option<&[Option<f64>]> {
        (self.levels.len() > 1 && self.points.len().checked_sub(self.walked) == Some(self.levels.len()))
            .then_some(&self.levels)
    }
    pub(super) fn changes_level(&self, km: f64) -> Option<bool> {
        let levels = self.levels()?;
        let k = self.points[self.walked..].partition_point(|p| p[2] <= km).saturating_sub(1);
        Some(levels[k..].iter().any(|z| z.unwrap_or_default() != levels[k].unwrap_or_default()))
    }
    pub(super) fn below(&self, km: f64) -> bool {
        let Some(levels) = self.levels() else { return false };
        let k = self.points[self.walked..].partition_point(|p| p[2] < km).clamp(1, levels.len() - 1);
        levels[k - 1].unwrap_or_default().min(levels[k].unwrap_or_default()) < 0.
    }
    fn distances(&self, p: Place) -> (f64, f64) {
        let (mut street, mut underground) = (f64::INFINITY, f64::INFINITY);
        let Some(levels) = self.levels() else { return (street, underground) };
        for (w, l) in self.points[self.walked..].windows(2).zip(levels.windows(2)) {
            let Some(q) = off_segment(p, point(&w[0]), point(&w[1])) else { continue };
            if l.iter().any(|z| z.unwrap_or_default() < 0.) {
                underground = underground.min(q.d)
            } else {
                street = street.min(q.d)
            }
        }
        (street, underground)
    }
}

impl Trip<'_> {
    fn emerges(&self, m: &mut Memory, l: &Step, f: Observation, fresh: bool) -> bool {
        if f.raw.acc > 0. && f.raw.acc <= 12. {
            if fresh {
                m.outside = m.outside.saturating_add(1);
            }
            return m.outside >= 3 || m.outside >= 2 && l.distances(f.point).0 < 25.;
        }
        if fresh {
            m.outside = 0;
        }
        let Some(last) = self.input.recent.last() else { return false };
        let since = m.below_since.unwrap_or(last.t).max(last.t - 20_000.);
        let samples: Vec<_> =
            self.input.recent.iter().rev().take_while(|s| s.t >= since && s.acc > 0. && s.acc <= 25.).collect();
        if samples.len() < 5 {
            return false;
        }
        let first = samples.last().unwrap();
        let dt = last.t - first.t;
        let net = dist_m(first.ll, last.ll);
        if dt < 8000. || net < 20. || !(0.5..=3.).contains(&(net * 1000. / dt)) {
            return false;
        }
        let mut sum = 0.;
        for w in samples.windows(2) {
            let hop = dist_m(w[0].ll, w[1].ll);
            if hop > net / 2. {
                return false;
            }
            sum += hop;
        }
        if net < 0.7 * sum {
            return false;
        }
        let (street, below) = l.distances(last.ll);
        street < 25. && street < below || below > 25. && below > l.distances(first.ll).1
    }
    pub(super) fn hold_below(
        &self,
        m: &mut Memory,
        prev: Option<Track>,
        s: &mut Snap,
        f: Observation,
        range: &projection::Projection,
        waiting: bool,
    ) -> bool {
        let below = prev.is_some_and(|t| self.below(t));
        if below {
            m.below_since.get_or_insert(f.raw.t);
        } else {
            m.below_since = None;
            m.outside = 0;
        }
        let Some(t) = prev else { return false };
        let i = t.snap.i;
        let l = &self.layout[i];
        let boarding = s.i == i + 1 && self.ride(s.i);
        let moved = boarding && self.moved(m, s.i, s.km_in);
        let release = range.carried
            || m.passed.is_some_and(|p| p >= i)
            || moved
                && s.d <= f.raw.acc.max(30.)
                && self.input.steps[s.i].t0.is_some_and(|at| self.now() >= at - 60_000.);
        let hold = below && !release && (!self.departed(i) || self.inside(i)) && !self.emerges(m, l, f, range.fresh);
        if !waiting {
            if hold {
                *s = t.snap;
            } else if !release && boarding && !moved && !self.departed(i) {
                if let Some((d, km)) = project(&l.points, f.point, t.snap.km_in)
                    .filter(|&(d, km)| d <= range.walk_tol && l.changes_level(km) == Some(true))
                {
                    *s = l.snap(i, km, d);
                }
            }
        }
        hold
    }
    pub(super) fn walk(&self, m: &Memory, e: &mut Effects, s: Snap, f: Observation, fresh: bool, tol: f64) -> bool {
        let st = &self.input.steps[s.i];
        let l = &self.layout[s.i];
        let left = (l.length() - s.km_in).max(0.) * 1000.;
        if fresh {
            if st.routed
                && !s.guess
                && !m.track.is_some_and(|t| t.counts.off)
                && s.km_in > 0.01
                && s.d <= f.acc.max(12.)
            {
                e.walked = Some(s.i);
            }
            let p = crate::tracking::Progress {
                at: f.raw.t,
                left_m: left,
                s_per_m: st.rate,
                previous_eta: st.eta,
                end_m: st.to.filter(|_| !st.got && !s.guess).map(|p| dist_m(p, f.point)),
                scheduled: st.t1,
                seen: st.seen,
            }
            .follow();
            if let Some(at) = p["got"].as_f64() {
                e.reached.push((s.i, at));
            }
            if let Some(at) = p["eta"].as_f64() {
                e.eta = Some(json!({"step":s.i,"at":at,"changed":p["changed"]}));
            }
        }
        let Some(walk) = &self.input.reroute else { return false };
        if self.station(s.i).is_some() {
            return true;
        }
        if s.guess || !st.routed || st.locked || m.track.is_some_and(|t| t.arrived || t.missed.is_some()) {
            return false;
        }
        let Some((d, km)) = l.points.get(l.walked..).and_then(|points| project(points, f.point, 0.)) else {
            return false;
        };
        let fix = guidance::Fix {
            at: f.raw.t,
            fresh,
            p: [f.point.lon, f.point.lat],
            acc: f.acc.max(f.raw.acc),
            under: l.below(km),
            d,
            km,
            tol,
            end_m: left.min(dist_m(f.point, l.end().unwrap())),
            off: m.track.is_some_and(|t| t.counts.off),
        };
        let mut next = guidance::Question {
            state: walk.state.clone(),
            step: s.i as i32,
            version: self.input.version,
            now: self.now(),
            event: guidance::Event::Fix(fix),
        }
        .next();
        if next.from_km.is_some() {
            let dep = st.next.and_then(|i| self.input.steps.get(i)?.t0);
            next.budget = Some(crate::ways::Reroute::live(self.now(), dep, st.change, st.final_walk, walk.margin_s));
        }
        let hold = next.hold;
        e.walk = Some(next);
        hold
    }
}
