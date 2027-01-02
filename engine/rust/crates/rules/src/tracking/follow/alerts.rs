//! The same observations drive the in-app instruction and the local alarms.
//! Times crossing the tracking boundary are milliseconds. The get-off book uses seconds.
use super::platforms::project;
use super::*;
use crate::get_off::{Look, Seen};

/// A ride that they are to get off, for the instruction and its alarm.
#[derive(Clone, Serialize)]
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[serde(rename_all = "camelCase")]
pub(crate) struct Exit {
    pub(crate) i: usize,
    pub(crate) available: bool,
    pub(crate) prepare: Option<f64>,
    pub(crate) departure: Option<f64>,
    pub(crate) comes_at: Option<f64>,
    pub(crate) near: bool,
    pub(crate) before: bool,
    pub(crate) measured: bool,
    pub(crate) soon: bool,
    pub(crate) prompt: bool,
    pub(crate) at_end: bool,
    /// It is still to come for them, and by its place far from there still.
    pub(crate) ahead: bool,
    pub(crate) far: bool,
    #[serde(skip)]
    pub(crate) remaining: Option<f64>,
    #[serde(skip)]
    pub(crate) look: Look,
}

impl Trip<'_> {
    fn comes_at(&self, m: &Memory, i: usize) -> Option<f64> {
        let (k, km, at) = m.last_seen?;
        if k != i {
            return None;
        }
        let r = &self.input.steps[i];
        let kms = &self.layout[i].stops;
        let next = (1..kms.len()).find(|&n| kms[n] > km)?;
        let arr = r.calls.get(next)?.at?;
        let dep = r.calls.get(next - 1)?.dep?;
        let end = r.t1?;
        let length = kms[next] - kms[next - 1];
        if arr < dep || end < arr || length <= 0. {
            return None;
        }
        Some(at + 0.9 * (((kms[next] - km) / length).min(1.) * (arr - dep) + end - arr))
    }

    fn set_off(&self, l: &Step, from: f64) -> bool {
        let fixes = &self.input.recent;
        if fixes.len() < 2 || fixes.iter().rev().take(2).any(|f| f.speed.unwrap_or_default() < 3.) {
            return false;
        }
        let Some(stood) = fixes.iter().rev().find(|f| f.speed.is_some_and(|v| v < 1.) && f.acc <= 50.) else {
            return false;
        };
        project(&l.points, stood.ll, 0.)
            .zip(project(&l.points, fixes.last().unwrap().ll, 0.))
            .is_some_and(|((_, a), (_, b))| a > from - 0.05 && b - a > 0.02)
    }

    fn stood(&self, l: &Step) -> Option<f64> {
        if self.input.vehicle.detected || !l.train() {
            return None;
        }
        let last = self.input.recent.last().filter(|f| f.t >= self.now() - 5000.)?;
        let mut since = last.t;
        for f in self.input.recent.iter().rev() {
            if f.speed.is_none_or(|v| v >= 0.5)
                || f.acc > 50.
                || since - f.t > 5000.
                || dist_m(f.ll, last.ll) >= 30. + f.acc
            {
                break;
            }
            since = f.t;
        }
        Some((last.t - since) / 1000.)
    }

    pub(super) fn exits(&self, m: &Memory) -> Vec<Exit> {
        let active = m.track.filter(|t| !t.counts.off);
        let from = m.track.map_or_else(|| m.last_seen.map_or(0, |p| p.0), |t| if t.counts.off { 0 } else { t.snap.i });
        let raw = self.input.fix.map(|f| f.raw);
        self.input
            .steps
            .iter()
            .enumerate()
            .filter_map(|(i, r)| {
                let arrival = r.t1?;
                if !self.ride(i) || self.input.steps.get(i + 1).is_some_and(|s| s.through) {
                    return None;
                }
                let l = &self.layout[i];
                let first = (0..=i).rev().find(|&k| !self.input.steps[k].through).unwrap_or(i);
                let was_on = (first..=i).any(|k| m.riding.contains(&k) || self.input.steps[k].onboard);
                let service = &self.input.steps[first..=i];
                let available = !service.iter().any(|s| s.cancelled) && !r.skip_to && (!service[0].skip_from || was_on);
                let prepare = (arrival - 120_000.).max(service[0].t0.unwrap_or_default());
                let past =
                    m.permanent || m.track.is_some_and(|t| t.arrived) || i < from || m.passed.is_some_and(|k| i <= k);
                let out = m.early == Some(i)
                    || m.track.is_some_and(|t| t.counts.off)
                        && self.input.vehicle.carried_on.is_none()
                        && was_on
                        && raw.is_some_and(|f| f.acc <= 30. && f.speed.is_some_and(|v| (0.5..=2.3).contains(&v)));
                let left = m.gone == Some(i) || out;
                let behind = m.reported == Some(i)
                    && !left
                    && self.input.vehicle.carried_on != Some(i)
                    && self.age() <= 90_000.
                    && raw.is_some_and(|f| f.acc <= 50.);
                let on = active.filter(|t| t.snap.i == i);
                let measured =
                    on.is_some_and(|t| !t.snap.guess) && self.age() <= 15_000. && raw.is_some_and(|f| f.acc <= 50.);
                let km = on.map_or(0., |t| m.shown.map_or(t.snap.km_in, |s| s.km_in));
                let last = r.calls.len().checked_sub(1).and_then(|end| (0..end).rev().find(|&k| !r.calls[k].skipped));
                let dep = last.and_then(|k| r.calls[k].dep);
                let span =
                    last.and_then(|k| l.stops.get(k).copied()).zip(l.stops.last().copied()).filter(|(a, b)| b > a);
                let way = span.zip(dep).filter(|&(_, d)| arrival > d);
                let usual = way.map(|((a, b), d)| (b - a) * 1e6 / (arrival - d));
                let remaining = way.map(|((a, b), d)| (b - km).max(0.) / (b - a) * (arrival - d));
                let close = remaining.map(|ms| ms <= 90_000.);
                let before = on.is_some()
                    && last.is_some_and(|k| k > 0)
                    && span.is_some_and(|(a, b)| {
                        let past = km - a;
                        let stands = if l.train() { 0.2_f64 } else { 0.04_f64 };
                        past <= 0.015
                            || past <= stands.min((b - a) / 2.)
                                && if self.age() <= 15_000. {
                                    !self.set_off(l, a)
                                } else {
                                    dep.is_some_and(|t| self.now() < t)
                                }
                    });
                let far = before || measured && close == Some(false) || behind;
                let near = measured && close == Some(true) && !before;
                let got_off = m.passed == Some(i)
                    || raw
                        .zip(r.to)
                        .filter(|(f, _)| self.age() <= 30_000. && f.acc <= 50.)
                        .map_or(self.now() >= arrival - 8000., |(f, p)| {
                            dist_m(f.ll, p) < (if l.train() { 300. } else { 150. }) + f.acc
                        });
                let earliest = self.comes_at(m, i);
                let seen = (measured && !past && !behind).then(|| Seen {
                    left: (l.length() - km).max(0.) * 1000.,
                    speed: raw.and_then(|f| f.speed).unwrap_or_default().max(0.),
                    usual,
                    stood: self.stood(l),
                    due: Some(arrival / 1000.),
                });
                let look = Look {
                    key: String::new(),
                    arrives: arrival.max(earliest.unwrap_or(arrival)) / 1000.,
                    is_ahead: !past && !left && available,
                    was_on: past && was_on && got_off,
                    is_there: !past && self.input.vehicle.standing == Some(i),
                    is_far: far,
                    seen,
                }
                .measured(self.now() / 1000.);
                let alarm = look.is_ahead && prepare < arrival && self.now() < arrival;
                Some(Exit {
                    i,
                    available,
                    prepare: alarm.then_some(prepare),
                    departure: dep.or(r.t0),
                    comes_at: earliest,
                    near,
                    before,
                    measured: measured && close.is_some(),
                    soon: close == Some(true) && (measured || earliest.is_none_or(|at| at - self.now() <= 90_000.)),
                    prompt: arrival - self.now() <= 300_000.
                        || on.is_some() && remaining.is_some_and(|ms| ms <= 300_000.),
                    at_end: on.is_some() && km + 0.03 >= l.length(),
                    ahead: look.is_ahead,
                    far: look.is_far,
                    remaining,
                    look,
                })
            })
            .collect()
    }
}
