//! The vias of a journey that is followed, looked through by its steps as the rules know them.
use super::*;

#[derive(Default)]
pub(crate) struct Followed {
    steps: Vec<Frame>,
    pub(crate) vias: Vec<Via>,
    now: f64,
    at: At,
}
/// Where they surely are on it, and what they stand at. `moved_off`: in a vehicle that is on its way.
#[derive(Clone, Copy, Default)]
pub(crate) struct At {
    pub(crate) step: Option<usize>,
    pub(crate) km_in: f64,
    pub(crate) here: Option<Place>,
    pub(crate) moved_off: bool,
}
/// How it stands with one of the vias. `at`: the step that leads to it.
pub(crate) struct Seen {
    pub(crate) at: Option<usize>,
    pub(crate) since: Option<f64>,
    pub(crate) behind: bool,
    pub(crate) remaining: f64,
    pub(crate) ask: bool,
}
impl Via {
    pub(crate) fn is_at(&self, other: &Self) -> bool {
        self.station == other.station && self.point == other.point
    }
}

fn point(p: Place) -> Point {
    Point { lat: p.lat, lon: p.lon }
}

impl Followed {
    pub(crate) fn of(trip: &Trip, laid: &Laid, now: f64, at: At) -> Self {
        Self { steps: laid.frames.clone(), vias: trip.vias.clone(), now, at }
    }
    /// The via `k`, from the first. None: the journey does not lead there, nor do they stand at it.
    pub(crate) fn see(&self, k: usize, asking: Asking) -> Option<Seen> {
        let (via, at) = (self.vias.get(k)?, self.at);
        let spot = Visit {
            steps: self.steps.clone(),
            vias: self.vias.clone(),
            station: via.station.clone(),
            n: self.vias.len() - k,
            stay_s: via.stay_s,
            place: at.step,
            now: self.now,
            here: at.here.map(point),
            km_in: at.km_in,
            moved_off: at.moved_off,
            asking,
            ..Default::default()
        }
        .locate()?;
        Some(Seen {
            at: spot.arrival.map(|_| spot.step),
            since: spot.since,
            behind: spot.behind,
            remaining: spot.remaining,
            ask: spot.ask,
        })
    }
    /// How long they stayed there by now (s), where they are not done with it.
    pub(crate) fn stayed(&self, k: usize) -> f64 {
        let seen = self.see(k, Asking::default()).filter(|s| !s.behind);
        seen.and_then(|s| s.since).map_or(0., |t| self.now - t)
    }
}

#[cfg(test)]
pub(crate) use told::Passed;
#[cfg(test)]
mod told {
    use super::*;
    use crate::tracking::follow::Live;
    use crate::tracking::projection::Step as Line;

    /// What was found out of a step. `moved`: its end is elsewhere now.
    pub(crate) struct Passed {
        pub(crate) got: Option<(f64, Place)>,
        pub(crate) moved: bool,
        pub(crate) seen: Option<f64>,
        pub(crate) walk_s: Option<f64>,
    }
    impl Followed {
        /// Of steps that a test says itself.
        pub(crate) fn new(vias: Vec<Via>, steps: &mut [Live], lines: &[Line]) -> Self {
            let stations = |st: &Live| -> Vec<Station> {
                st.calls
                    .iter()
                    .map(|c| Station { id: c.station.clone().unwrap_or_default(), skipped: c.skipped })
                    .collect()
            };
            let secs = |t: Option<f64>| t.map(|t| t / 1000.);
            let mut frames = Vec::new();
            for (i, st) in steps.iter().enumerate() {
                let kind = match (lines[i].ride(), st.change) {
                    (true, _) => Kind::Ride,
                    (_, true) => Kind::Change,
                    _ => Kind::Walk,
                };
                let beside =
                    |k: Option<usize>| k.and_then(|k| steps.get(k)).filter(|_| kind == Kind::Change).map(stations);
                frames.push(Frame {
                    kind,
                    via: st.side,
                    stops: stations(st),
                    off: beside(i.checked_sub(1)).and_then(|s| s.last().cloned()),
                    on: beside(Some(i + 1)).and_then(|s| s.first().cloned()),
                    stations: st.stations.clone(),
                    minutes: st.walk_ms.map_or(0, |ms| (ms / 60_000.).round() as i32),
                    t0: secs(st.t0),
                    t1: secs(st.t1),
                    stop_km: lines[i].stops.clone(),
                    ..Default::default()
                });
            }
            for (i, s) in steps.iter_mut().enumerate() {
                s.via = onward(&frames, i);
            }
            if vias.len() > 1 {
                let end = |p: Option<&[f64; 3]>| p.map(|p| Point { lat: p[0], lon: p[1] });
                let ends: Vec<_> = lines.iter().map(|l| [end(l.points.first()), end(l.points.last())]).collect();
                let placed = anchors(&frames, &ends, &vias);
                for (s, anchors) in frames.iter_mut().zip(placed) {
                    s.anchors = Some(anchors);
                }
            }
            Self { steps: frames, vias, ..Default::default() }
        }
        pub(crate) fn at(&mut self, now: f64, at: At, passed: impl Iterator<Item = Passed>) {
            (self.now, self.at) = (now / 1000., at);
            for (s, p) in self.steps.iter_mut().zip(passed) {
                (s.got, s.point) = p.got.map(|(t, p)| (t / 1000., point(p))).unzip();
                (s.moved, s.seen, s.walk_s) = (p.moved, p.seen.map(|t| t / 1000.), p.walk_s);
            }
        }
    }
}
