use super::*;
use crate::tracking::{Rolling, Sample, ROLL_WINDOW};
use crate::{
    boarding,
    geo::{between, off_segment, offset, xy, Line},
};

pub(super) fn point(p: &[f64; 3]) -> Place {
    Place { lat: p[0], lon: p[1] }
}
fn lnglat(p: Place) -> [f64; 2] {
    [p.lon, p.lat]
}
impl Step {
    pub(crate) fn ride(&self) -> bool {
        !matches!(self.mode, Mode::Foot)
    }
    pub(super) fn train(&self) -> bool {
        matches!(self.mode, Mode::Train)
    }
    pub(super) fn end(&self) -> Option<Place> {
        self.points.last().map(point)
    }
    pub(crate) fn length(&self) -> f64 {
        self.points.last().map_or(0., |p| p[2])
    }
    pub(crate) fn done(&self) -> f64 {
        self.points.get(self.walked).map_or(0., |p| p[2])
    }
    pub(super) fn snap(&self, i: usize, km_in: f64, d: f64) -> Snap {
        Snap { i, km_in, km: self.start + km_in, d, cost: d, ..Snap::default() }
    }
    /// How far off what is left of a walk they are (m), and where that is in the whole step (km).
    pub(crate) fn ahead_of(&self, p: Place) -> Option<(f64, f64)> {
        project(self.points.get(self.walked..)?, p, 0.)
    }
    /// How far off all of it they are (m), and where that is (km).
    pub(crate) fn beside(&self, p: Place) -> Option<(f64, f64)> {
        project(&self.points, p, 0.)
    }
    pub(crate) fn at(&self, km: f64) -> Option<Place> {
        let k = self.points.partition_point(|p| p[2] < km);
        if k == 0 {
            return self.points.first().map(point);
        }
        let a = &self.points[k - 1];
        let Some(b) = self.points.get(k) else { return self.end() };
        Some(between(point(a), point(b), ((km - a[2]) / (b[2] - a[2]).max(1e-12)).clamp(0., 1.)))
    }
    fn platform(&self) -> f64 {
        let a = self.stops.first().copied().unwrap_or_default();
        let gap = self.stops.get(1).map_or(f64::INFINITY, |b| (b - a) / 2.);
        a + gap.clamp(0.05, if self.train() { 0.3 } else { 0.1 })
    }
    fn arrival_axis(&self) -> Option<Line> {
        if !self.train() {
            return None;
        }
        let end = self.end()?;
        let first = (self.length() - 0.2).max(0.);
        let (x, y) = xy(end, self.at((self.length() - 0.1).max(0.))?);
        let len = x.hypot(y);
        if len <= 1. {
            return None;
        }
        let mut axis = vec![self.at(first)?];
        axis.extend(self.points.iter().rev().take_while(|p| p[2] > first).map(point));
        axis[1..].reverse();
        axis.push(offset(end, x / len * 200., y / len * 200.));
        Some(Line::new(axis))
    }
    fn platform_end(&self, axis: &Line) -> Option<usize> {
        if self.ride() || self.walked >= self.points.len() {
            return None;
        }
        Some(
            self.walked
                + self.points[self.walked + 1..]
                    .iter()
                    .take_while(|p| axis_distance(axis, point(p), 0.) <= 30.)
                    .count(),
        )
    }
}
fn axis_distance(axis: &Line, p: Place, from: f64) -> f64 {
    axis.points
        .windows(2)
        .enumerate()
        .filter(|(k, _)| axis.cum[*k + 1] > from)
        .filter_map(|(_, w)| off_segment(p, w[0], w[1]).map(|q| q.d))
        .fold(f64::INFINITY, f64::min)
}
pub(super) fn project(points: &[[f64; 3]], p: Place, from: f64) -> Option<(f64, f64)> {
    if let [one] = points {
        return Some((dist_m(point(one), p), one[2]));
    }
    points
        .windows(2)
        .filter(|w| w[1][2] >= from)
        .map(|w| {
            let (a, b) = (point(&w[0]), point(&w[1]));
            let (k0, k1) = (w[0][2], w[1][2]);
            let Some(q) = off_segment(p, a, b) else { return (dist_m(p, a), k0) };
            let k = k0 + q.t * (k1 - k0);
            if k >= from || k1 <= k0 {
                (q.d, k)
            } else {
                (dist_m(p, between(a, b, (from - k0) / (k1 - k0))), from)
            }
        })
        .min_by(|a, b| a.0.total_cmp(&b.0))
}

#[derive(Clone, Default)]
pub(crate) struct Boarding {
    key: String,
    state: Option<String>,
    pub(crate) result: BoardingAt,
}
/// The ride at whose platform they are, or may be, and the one at another platform of which they are.
#[derive(Clone, Copy, Debug, Default, Serialize)]
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
pub(crate) struct BoardingAt {
    pub(super) ride: Option<usize>,
    fits: Option<usize>,
    pub(super) other: Option<usize>,
}
#[derive(Clone, Copy)]
pub(super) struct Arrival {
    pub(super) snap: Option<Snap>,
    pub(super) d: f64,
    pub(super) same: bool,
    pub(super) flat: bool,
}

impl Trip<'_> {
    pub(super) fn threshold(&self, m: &Memory, i: usize) -> f64 {
        let l = &self.layout[i];
        if m.rolling.contains(&i) || self.input.steps[i].onboard {
            l.stops.first().copied().unwrap_or_default() + 0.05
        } else {
            l.platform()
        }
    }
    pub(super) fn moved(&self, m: &Memory, i: usize, km: f64) -> bool {
        km > self.threshold(m, i)
    }
    pub(super) fn rolling(&self, m: &mut Memory, s: Snap) {
        if !self.ride(s.i) || s.km_in <= 0.05 || self.moved(m, s.i, s.km_in) {
            return;
        }
        let Some(last) = self.input.recent.last() else { return };
        let samples = self
            .input
            .recent
            .iter()
            .filter(|f| f.t > last.t - ROLL_WINDOW)
            .filter_map(|f| {
                let (d, km) = project(&self.layout[s.i].points, f.ll, 0.)?;
                Some(Sample { at: f.t, acc: f.acc, d, km })
            })
            .collect();
        let q = Rolling { departure: self.input.steps[s.i].t0, last: last.t, speed: last.speed, samples };
        if q.rolling() {
            m.rolling.insert(s.i);
        }
    }
    pub(super) fn to_platform(&self, s: Snap, p: Place) -> f64 {
        if s.d <= 30. || self.ride(s.i) || !self.ride(s.i + 1) || self.layout[s.i].length() - s.km_in > 0.05 {
            return f64::INFINITY;
        }
        let l = &self.layout[s.i + 1];
        let far = l.platform();
        let end = (l.points.partition_point(|p| p[2] < far) + 1).min(l.points.len());
        project(&l.points[..end], p, 0.).filter(|&(_, km)| km <= far).map_or(f64::INFINITY, |q| q.0)
    }
    pub(super) fn alight(&self, m: &Memory, s: Snap, p: Place, tol: f64) -> Option<Arrival> {
        let r = s.i.checked_sub(usize::from(!self.ride(s.i)))?;
        let off = s.i == r && m.track.is_some_and(|t| t.snap.i == r + 1);
        let t1 = self.input.steps[r].t1?;
        if s.d <= 30. && !off
            || m.left_platform.contains(&r)
            || self.now() < t1 - 300_000.
            || self.now() > t1.max(m.rode_at.get(&r).copied().unwrap_or_default()) + 300_000.
        {
            return None;
        }
        let l = &self.layout[r];
        let axis = l.arrival_axis()?;
        let d = axis_distance(&axis, p, if off { 0. } else { axis.cum[axis.cum.len() - 2] });
        if d > tol {
            return None;
        }
        let mut a = Arrival { snap: None, d, same: false, flat: false };
        if self.now() >= t1 {
            if let Some(w) = self.layout.get(r + 1) {
                if let Some(end) = w.platform_end(&axis) {
                    let (distance, km) = project(&w.points[w.walked..=end], p, 0.)?;
                    a.flat = !self.input.steps[r + 1].climbs && !w.changes_level(0.).unwrap_or_default();
                    a.same = a.flat
                        && self.layout.get(r + 2).is_some_and(Step::train)
                        && end + 1 == w.points.len()
                        && w.length() - km <= 0.05;
                    a.snap = Some(w.snap(r + 1, km, distance));
                }
            }
        }
        Some(a)
    }
    pub(super) fn note_arrival(&self, m: &mut Memory, s: Snap) {
        if self.ride(s.i) {
            m.rode_at.insert(s.i, self.now());
            return;
        }
        let Some(r) = s.i.checked_sub(1) else { return };
        if m.left_platform.contains(&r) {
            return;
        }
        let Some(axis) = self.layout[r].arrival_axis() else { return };
        let l = &self.layout[s.i];
        if l.platform_end(&axis).is_some_and(|k| s.km_in > l.points[k][2] + 0.03) {
            m.left_platform.insert(r);
        }
    }
    pub(super) fn station_progress(
        &self,
        m: &mut Memory,
        prev: Option<Track>,
        s: &mut Snap,
        f: Observation,
        range: &projection::Projection,
    ) {
        if range.carried {
            m.boarding = Boarding::default();
            return;
        }
        if let Some(t) = prev {
            let i = t.snap.i;
            if let Some(st) = self.station(i) {
                if m.passed.is_none_or(|k| k < i) && !(st.there && s.i > i && self.ride(s.i) && s.km_in > 0.05) {
                    *s = t.snap;
                }
            }
            if f.raw.acc > 50.
                && self.departed(i)
                && self.layout[i + 1].points.first().is_some_and(|p| dist_m(f.point, point(p)) > 200. + f.raw.acc)
            {
                m.boarding = Boarding::default();
                return;
            }
        }
        let r = s.i + usize::from(!self.ride(s.i));
        if !self.ride(r)
            || m.riding.contains(&r)
            || s.i == r && self.moved(m, r, s.km_in)
            || self.layout[r].points.is_empty()
        {
            m.boarding = Boarding::default();
            return;
        }
        let live = &self.input.steps[r];
        let key = if live.key.is_empty() { r.to_string() } else { live.key.clone() };
        let l = &self.layout[r];
        let on = l.platform().min(if l.train() { 0.2 } else { 0.05 });
        let mut axis: Vec<_> = l.points.iter().take_while(|p| p[2] < on).map(|p| lnglat(point(p))).collect();
        axis.extend(l.at(on).map(lnglat));
        let w = r.checked_sub(1).filter(|&i| !self.ride(i));
        let mut came = Vec::new();
        if w.is_some() && r > 1 && self.ride(r - 2) {
            let a = &self.input.steps[r - 2];
            let same = a
                .arrival_key
                .as_ref()
                .zip(live.departure_key.as_ref())
                .map_or_else(|| a.to.zip(live.from).is_some_and(|(a, b)| dist_m(a, b) < 15.), |(a, b)| a == b);
            if !same {
                let prev = &self.layout[r - 2];
                let from = (prev.length() - 0.2).max(0.);
                came.extend(prev.points.iter().rev().take_while(|p| p[2] > from).map(|p| lnglat(point(p))));
                came.extend(prev.at(from).map(lnglat));
            }
        }
        let walk = prev.filter(|t| t.snap.i == s.i && self.below(*t)).map_or(*s, |t| t.snap);
        let mut left = 0.;
        let mut climbs = false;
        if let Some(i) = w {
            let line = &self.layout[i];
            let was = m.track.filter(|t| t.snap.i == i);
            if s.i != r {
                left = (line.length() - walk.km_in).max(0.) * 1000. + walk.d;
                climbs = line.changes_level(walk.km_in).unwrap_or(self.input.steps[i].climbs);
            } else if was.is_none_or(|t| line.length() - t.snap.km_in >= 0.03) {
                left = line.length() * 1000.;
                climbs = was.is_some_and(|t| line.changes_level(t.snap.km_in).unwrap_or(self.input.steps[i].climbs));
            }
        }
        let station = self.station(s.i);
        let look = |state: Option<String>, fix: Option<Reading>, now: f64| {
            boarding::Question {
                state,
                key: key.clone(),
                now,
                axis: axis.clone(),
                rail: l.train(),
                own: live.own.map(lnglat),
                others: live.others.iter().copied().map(lnglat).collect(),
                came: came.clone(),
                walk_end: w.and_then(|i| self.layout[i].end()).map(lnglat),
                left,
                climbs,
                matched: station.is_some(),
                on_platform: station.is_some_and(|s| s.there),
                elsewhere: station.is_some_and(|s| s.elsewhere),
                fix: fix.map(|f| boarding::Fix { at: f.t, p: lnglat(f.ll), acc: f.acc, speed: f.speed }),
            }
            .next()
        };
        let mut state = m.boarding.state.take();
        if m.boarding.key != key {
            state = None;
            if station.is_none() {
                let since = m.rode_at.range(..r).fold(f.raw.t - 45_000., |a, (_, b)| a.max(*b));
                for h in self.input.recent.iter().filter(|h| h.t > since && h.t < f.raw.t) {
                    state = Some(look(state, Some(*h), h.t).state);
                }
            }
        }
        let out = look(state, range.fresh.then_some(f.raw), self.now());
        m.boarding = Boarding {
            key,
            state: Some(out.state),
            result: BoardingAt {
                ride: out.there.then_some(r),
                fits: out.fits.then_some(r),
                other: out.other.then_some(r),
            },
        };
    }
}
