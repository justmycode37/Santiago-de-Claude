//! When each step of a journey begins and ends by what is known now, what is left at each change, and where its vias are.
use super::open::Shown;
use super::record::Record;
use super::trip::{arrival, departure, stands, station, Ride, Shape, Trip, Walking};
use super::*;
use crate::live::vehicle;
use crate::tracking::{follow as known, projection::Step as Line};
use kante_ways::identity::station_uic;

/// What was found out of a step while they were followed. Times in Unix seconds.
#[derive(Clone, Default)]
pub(crate) struct Found {
    /// When they came to its end, and where that was.
    pub(crate) got: Option<(f64, Place)>,
    /// It was still ahead of them then.
    pub(crate) seen: Option<f64>,
    /// Of a walk from where they were: when they come to its end, and how long all of it takes.
    pub(crate) eta: Option<f64>,
    pub(crate) walk_s: Option<f64>,
    pub(crate) minutes: Option<u32>,
    /// Seconds for each metre of it, and how long one asked for in its place may take.
    pub(crate) rate: Option<f64>,
    pub(crate) limit_s: Option<u32>,
    /// Some of it is behind them.
    pub(crate) walked: bool,
}

/// A step of a journey by now. Times in Unix seconds. Rides are counted from the first, of the journey's rides.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Stage {
    kind: Kind,
    /// The ride it is. Of a change, or a walk: the one before it, and the one it leads to.
    ride: Option<usize>,
    from: Option<usize>,
    next: Option<usize>,
    /// The rides before and after it, none across the stay at a via.
    prev_ride: Option<usize>,
    next_ride: Option<usize>,
    /// The legs of the engine's journey it is made of.
    legs: Vec<usize>,
    /// It leads to a via, or on from one.
    via: Option<Side>,
    /// The vias it is at.
    vias: Vec<Anchor>,
    final_walk: bool,
    minutes: i32,
    /// The walk's own time.
    walk_s: Option<f64>,
    /// Which of the ways told (`ways`) it goes by: none, by the one it was planned with. `lost`: that led elsewhere, and there is no other yet.
    way: Option<usize>,
    lost: bool,
    /// Where a walk begins, and where it leads. Its line may end a little beside.
    start: Option<Place>,
    goal: Option<Place>,
    /// Its way is known: the engine's, or (`indoor`) the one of the station's own model.
    routed: bool,
    indoor: bool,
    /// Its time is reckoned from the distance. `new_way`: a platform changed, and nobody knows the way to it yet.
    estimated: bool,
    new_way: bool,
    /// Its way is not known and drawn straight. So many metres it is then, where they can be said.
    unknown: bool,
    metres: Option<f64>,
    /// Goes back with the answer (`ways`) when the walk is asked for once more. `due`: that is to be done now.
    ends: Option<String>,
    due: bool,
    /// How many seconds its walk may take: what there is for a change, or is left of it for a walk from where they were.
    room: Option<f64>,
    /// Some of it is behind them.
    walked: bool,

    t0: Option<f64>,
    t1: Option<f64>,
    /// When it is over: when they were seen at its end, and not before now while they are on it.
    end: Option<f64>,
    got: Option<f64>,
    seen: Option<f64>,
    /// Of a walk from where they were: when they come to its end, and seconds for each metre of it.
    eta: Option<f64>,
    rate: Option<f64>,
    /// What is left of a change, or at the ride that a walk to or from a via leads to (the step `onward`).
    spare: Option<Margin>,
    onward: Option<usize>,
    /// Of a ride: where its vehicle is along it, between which of its stops.
    vehicle: Option<vehicle::Whereabouts>,
}

/// When it is, in Unix seconds: by the clock of the stop times, and by the engine's, which the places of the vehicles go by.
#[derive(Clone, Copy)]
pub(crate) struct When {
    pub(crate) now: f64,
    pub(crate) engine: f64,
}

/// A journey, laid out.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub(crate) struct Laid {
    steps: Vec<Stage>,
    /// Each of the vias, from the first. None: the journey does not go through it, or not any more.
    vias: Vec<Option<Spot>>,
    /// When they set out, or without a walk when the first ride leaves, and when they are there.
    pub(crate) start: f64,
    pub(crate) end: f64,
    /// The first ride ahead that cannot be reached in time.
    pub(crate) lost: Option<usize>,
    /// Where each step lies, and the journey itself by now. While it is followed only after either has changed.
    pub(crate) lines: Option<Vec<Shape>>,
    pub(crate) shown: Option<Shown>,
    #[serde(skip)]
    pub(super) frames: Vec<Frame>,
}

/// A journey to be shown as it is now, where nobody follows it.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Lay {
    trip: Told,
    /// Unix seconds.
    now: f64,
    /// That of the engine's clock, where it is another.
    engine_now: Option<f64>,
    /// Without its lines, and without the journey where that is the one that was told.
    #[serde(default)]
    bare: bool,
}
impl Lay {
    /// None: that is no journey of the engine's.
    pub(crate) fn laid(self) -> Option<Laid> {
        let record = Record::read(&self.trip.journey).ok()?;
        let told = self.trip.journey.clone();
        let trip = self.trip.read(&record, None).ok()?;
        let mut laid =
            trip.lay(When { now: self.now, engine: self.engine_now.unwrap_or(self.now) }, &[], &At::default());
        laid.lost = trip.lost(&laid, 0, self.now);
        if self.bare {
            laid.shown = Some(Shown::brief(&record, &trip, &told));
        } else {
            (laid.lines, laid.shown) = (Some(trip.shapes()), Some(Shown::of(&record, &trip)));
        }
        Some(laid)
    }
}

impl Trip {
    fn end(c: &pb::StopCall) -> End {
        let title = c.quay.as_ref().map_or_else(String::new, |q| q.station_name.clone());
        End { title, id: station(c).into(), point: stands(c).map(|p| Point { lat: p.lat, lon: p.lon }) }
    }
    /// The steps with all that they are timed by.
    fn frames(&self, found: &[Found]) -> Vec<Frame> {
        let said = &self.said;
        let free_at = said.free_at.filter(|_| self.rides.last().is_some_and(|r| self.is_told(r)));
        // A stay nobody told of is in the engine's time only.
        let untold = |r: &Step| self.vias.is_empty() && r.final_walk && free_at.is_some();
        let there = |c: &pb::StopCall| Station { id: station(c).into(), skipped: c.skipped };
        let frame = |(i, r): (usize, &trip::Row)| {
            let is = &r.is;
            let ride = is.ride.map(|n| &self.rides[n]);
            let (from, next) = (is.from.map(|n| &self.rides[n]), is.next.map(|n| &self.rides[n]));
            let known = found.get(i).cloned().unwrap_or_default();
            let foot = r.foot.as_ref();
            let walk_s = known.walk_s.or(foot.and_then(|f| f.walk_s));
            let last = self.rides.last().filter(|_| untold(is));
            let mut f = Frame {
                kind: is.kind,
                via: is.via.filter(|_| !untold(is)),
                stops: ride.map_or_else(Vec::new, |r| r.stops.iter().map(there).collect()),
                off: from.map(|r| there(r.to())),
                on: next.map(|r| there(r.from())),
                stations: foot.map_or_else(Vec::new, |f| f.stations.clone()),
                minutes: known.minutes.map_or(foot.map_or(0, |f| f.minutes), |m| m as i32),
                anchors: (self.vias.len() > 1).then(|| is.vias.clone()),
                arrival: ride.or(from).or(last).and_then(|r| arrival(r.to())),
                departure: ride.or(next).and_then(|r| departure(r.from())),
                walk_s,
                wait_s: foot.map_or(0., |f| f.wait_s),
                final_walk: is.final_walk,
                planned_end: foot.and_then(|f| f.arr),
                free_at: free_at.map(f64::from),
                eta: known.eta,
                got: known.got.map(|g| g.0),
                moved: known.got.is_some_and(|g| !self.is_end(i, g.1)),
                seen: known.seen,
                point: known.got.map(|(_, p)| Point { lat: p.lat, lon: p.lon }),
                stop_km: self.lines[i].stops.clone(),
                board: ride.map(|r| Self::end(r.from())),
                alight: ride.map(|r| Self::end(r.to())),
                ..Default::default()
            };
            if let Some(foot) = foot.filter(|_| is.kind == Kind::Walk) {
                (f.t0, f.t1) = self.sets_out(i, foot, walk_s.unwrap_or_default());
            }
            if is.kind == Kind::Arrive {
                f.t1 = Some(self.arr);
            }
            f
        };
        self.rows.iter().enumerate().map(frame).collect()
    }
    /// The first walk leads to the first ride, and ends when the engine says: one that takes longer begins sooner. The others are timed by what comes before them.
    fn sets_out(&self, i: usize, foot: &Walking, walk_s: f64) -> (Option<f64>, Option<f64>) {
        let said = self.rides.first().is_none_or(|r| self.is_told(r));
        let late = if i == 0 && said && self.said.leave > 0 { f64::from(self.said.leave) - self.dep } else { 0. };
        let start = foot.dep.unwrap_or(self.dep) + late;
        if i == 0 && self.rows[0].is.next.is_some() {
            let there = self.said.be_there.filter(|_| said).map_or(start + foot.engine_s.unwrap_or(walk_s), f64::from);
            return (Some(there - walk_s), Some(there));
        }
        (Some(start), Some(start + walk_s))
    }
    /// The step still ends where they were seen to come to its end.
    pub(crate) fn is_end(&self, i: usize, p: Place) -> bool {
        self.rows[i].is.ride.is_some()
            || self.lines[i].points.last().is_some_and(|e| dist_km(p, Place { lat: e[0], lon: e[1] }) < 0.001)
    }
    fn judged(&self, i: usize, frames: &[Frame], times: &[Time], now: f64) -> Option<Margin> {
        let next = self.rows[i].is.next.filter(|_| self.rows[i].is.kind == Kind::Change)?;
        let foot = self.rows[i].foot.as_ref()?;
        Connection {
            step: frames[i].clone(),
            vias: self.vias.clone(),
            previous_end: i.checked_sub(1).and_then(|k| times[k].end),
            end: times[i].end,
            now,
            extra_s: self.margin_s,
            engine_s: foot.engine_s,
            said: self.changes[next - 1].clone(),
        }
        .timing()
    }
    /// How many seconds there are for the walk of a change between these times.
    pub(super) fn room(&self, i: usize, arr: Option<f64>, dep: Option<f64>) -> Option<f64> {
        let step = Frame { arrival: arr, departure: dep, ..self.frames(&[]).swap_remove(i) };
        Connection { step, vias: self.vias.clone(), extra_s: self.margin_s, ..Default::default() }.timing()?.room
    }

    /// How long they stay at places between the ride before step `i` and the ride `to`.
    fn stays(&self, i: usize, to: usize) -> f64 {
        let from = (0..i).rev().find(|&k| self.rows[k].is.ride.is_some());
        let mut seen = Vec::new();
        for k in from.unwrap_or(0)..=to {
            let last = self.lines[k].stops.len().saturating_sub(1);
            let at_end = |v: &Anchor| v.stop == Some(if k == to { 0 } else { last });
            let here = |v: &&Anchor| Some(k) != from && k != to || at_end(v);
            seen.extend(self.rows[k].is.vias.iter().filter(here).map(|v| v.n));
        }
        seen.sort_unstable();
        seen.dedup();
        seen.iter().map(|n| self.vias[self.vias.len() - n].stay_s).sum()
    }
    /// The engine has said something of it, and not only of another vehicle in its place.
    fn is_told(&self, r: &Ride) -> bool {
        self.said.rides.iter().any(|s| s.first_leg as usize == r.first)
    }
    pub(crate) fn shapes(&self) -> Vec<Shape> {
        self.rows.iter().map(|r| r.drawn.shown()).collect()
    }
    /// It by now, and by where they are on it.
    pub(crate) fn lay(&self, when: When, found: &[Found], at: &At) -> Laid {
        let now = when.now;
        let mut frames = self.frames(found);
        let clock = Clock { steps: frames.clone(), vias: self.vias.clone(), place: at.step, now };
        let times = clock.retime();
        for (f, t) in frames.iter_mut().zip(&times) {
            (f.t0, f.t1) = (t.t0, t.t1);
        }
        let steps = (0..self.rows.len()).map(|i| {
            let (r, f, t) = (&self.rows[i], &frames[i], &times[i]);
            let foot = r.foot.as_ref();
            let change = self.judged(i, &frames, &times, now);
            let room = change.as_ref().and_then(|c| c.room);
            let asks = foot.filter(|_| r.is.ride.is_none()).map(|w| w.asks(room));
            let by_way = t.via_spare.map(|s| Margin {
                spare: Some(s),
                stay_s: t.onward.map_or(0., |to| self.stays(i, to)),
                level: t.via_level.clone().unwrap_or_default(),
                ..Default::default()
            });
            let is = |of: fn(&Walking) -> bool| foot.is_some_and(of);
            let lies = r.drawn.is_line();
            let known = found.get(i).cloned().unwrap_or_default();
            Stage {
                kind: r.is.kind,
                ride: r.is.ride,
                from: r.is.from,
                next: r.is.next,
                prev_ride: r.is.prev_ride,
                next_ride: r.is.next_ride,
                legs: r.legs.clone(),
                via: r.is.via,
                vias: r.is.vias.clone(),
                final_walk: r.is.final_walk,
                minutes: f.minutes,
                walk_s: f.walk_s,
                way: foot.and_then(|w| w.way),
                lost: is(|w| w.lost),
                start: foot.and_then(|w| w.places[0]),
                goal: foot.and_then(|w| w.places[1]),
                routed: is(|w| w.routed),
                indoor: is(|w| w.indoor),
                estimated: is(|w| w.estimated),
                new_way: is(|w| w.new_way),
                unknown: is(|w| w.unknown),
                metres: foot.and_then(|w| w.metres),
                due: lies && asks.as_ref().is_some_and(|a| a.1),
                ends: asks.map(|a| a.0),
                room: known.limit_s.map(f64::from).or(room.filter(|_| !is(|w| w.walked))),
                walked: known.walked,
                t0: t.t0,
                t1: t.t1,
                end: t.end,
                got: f.got.filter(|_| !f.moved),
                seen: f.seen,
                eta: f.eta,
                rate: known.rate,
                spare: change.or(by_way),
                onward: t.onward,
                vehicle: r.is.ride.and_then(|n| self.vehicle(i, &self.rides[n], when)),
            }
        });
        let steps: Vec<_> = steps.collect();
        let vias = (0..self.vias.len()).map(|k| self.visit(&frames, k, now, at)).collect();
        let first = self.rows.first().filter(|r| r.is.kind == Kind::Walk).and(times.first()).and_then(|t| t.t0);
        let ride = self.rides.first();
        let said = ride.filter(|r| self.said.leave > 0 && self.is_told(r)).map(|_| self.said.leave.into());
        let start = first.or(said).or(ride.and_then(|r| departure(r.from()))).unwrap_or(self.dep);
        let end = times.last().and_then(|t| t.t1).unwrap_or(self.arr);
        Laid { steps, vias, start, end, lost: None, lines: None, shown: None, frames }
    }
    /// The first ride that cannot be reached in time, by a change or a walk from a via from step `from` on.
    pub(crate) fn lost(&self, laid: &Laid, from: usize, now: f64) -> Option<usize> {
        let is_lost = |&(i, s): &(usize, &Stage)| {
            let Some(left) = s.spare.as_ref().filter(|m| m.spare.is_some() && m.level == "missed") else {
                return false;
            };
            let first = s.vias.first().map(|v| self.vias.len() - v.n);
            if s.kind == Kind::Change {
                let (Some(arr), Some(dep)) = (
                    s.from.and_then(|n| arrival(self.rides[n].to())),
                    s.next.and_then(|n| departure(self.rides[n].from())),
                ) else {
                    return false;
                };
                let last = s.vias.last().map(|v| self.vias.len() - v.n).filter(|_| left.stay_s > 0.);
                let there = last.and_then(|k| laid.vias[k].as_ref()).filter(|v| v.step == i).and_then(|v| v.arrival);
                return now < dep.max(arr).max(there.unwrap_or(arr) + left.stay_s);
            }
            let dep = s.onward.and_then(|to| laid.steps[to].t0);
            let there = if s.via == Some(Side::To) { s.end } else { i.checked_sub(1).and_then(|k| laid.steps[k].end) };
            now < dep.unwrap_or(0.).max(there.unwrap_or(0.) + first.map_or(0., |k| self.vias[k].stay_s))
        };
        let (_, step) = laid.steps.iter().enumerate().skip(from).find(is_lost)?;
        if step.kind == Kind::Change {
            step.next
        } else {
            step.onward.and_then(|to| laid.steps[to].ride)
        }
    }
    /// When it is over by its times alone. By where they were seen it would be later and later for who is nowhere on it any more.
    pub(crate) fn over(&self, now: f64, found: &[Found]) -> f64 {
        let steps = self.frames(found).into_iter().map(|f| Frame { seen: None, ..f }).collect();
        let clock = Clock { steps, vias: self.vias.clone(), place: None, now };
        clock.retime().last().and_then(|t| t.t1).unwrap_or(self.arr)
    }
    /// The via `k`, from the first.
    pub(super) fn visit(&self, frames: &[Frame], k: usize, now: f64, at: &At) -> Option<Spot> {
        let via = self.vias.get(k)?;
        Visit {
            steps: frames.to_vec(),
            vias: self.vias.clone(),
            station: via.station.clone(),
            n: self.vias.len() - k,
            stay_s: via.stay_s,
            place: at.step,
            now,
            here: at.here.map(|p| Point { lat: p.lat, lon: p.lon }),
            km_in: at.km_in,
            moved_off: at.moved_off,
            about: self.places.get(k).cloned(),
            origin: self.origin.clone(),
            destination: self.destination.clone(),
            ..Default::default()
        }
        .locate()
    }

    /// The steps as they are followed by these times. Milliseconds.
    pub(crate) fn live(&self, laid: &Laid, now: f64) -> Vec<known::Live> {
        let row = |(i, r): (usize, &trip::Row)| {
            let f = &laid.frames[i];
            let base = known::Live { t0: ms(f.t0), t1: ms(f.t1), via: laid.steps[i].onward, ..Default::default() };
            let tight = i > 0 && laid.steps[i].spare.as_ref().is_some_and(|m| m.level == "missed");
            let base = known::Live { vehicle_km: laid.steps[i].vehicle.as_ref().map(|v| v.km), tight, ..base };
            match (r.is.ride, &r.foot) {
                (Some(n), _) => riding(base, &self.rides[n], n, now),
                (_, Some(foot)) => self.walking(base, r, foot, &self.lines[i]),
                _ => base,
            }
        };
        self.rows.iter().enumerate().map(row).collect()
    }
    fn walking(&self, base: known::Live, r: &trip::Row, foot: &Walking, line: &Line) -> known::Live {
        let change = r.is.kind == Kind::Change;
        known::Live {
            walk_ms: change.then_some(f64::from(foot.minutes) * 60_000.),
            change,
            routed: foot.routed,
            indoor: foot.indoor,
            final_walk: !change && r.is.final_walk,
            next: r.is.next_ride.and_then(|n| self.rows.iter().position(|r| r.is.ride == Some(n))),
            side: r.is.via,
            stations: if change { foot.stations.clone() } else { vec![] },
            to: line.points.last().map(|p| Place { lat: p[0], lon: p[1] }),
            locked: !foot.mapped,
            climbs: foot.climbs,
            pieces: foot.pieces.clone(),
            ..base
        }
    }
    /// Where the vehicle of a ride is along its line.
    fn vehicle(&self, i: usize, r: &Ride, when: When) -> Option<vehicle::Whereabouts> {
        let now = when.now;
        let place = |n: usize, seq: u32| r.indices.iter().find(|x| x.leg == n && x.seq == seq).map(|x| x.stop);
        let stops = r.stops.iter().zip(&self.lines[i].stops);
        let legs = r.legs.iter().enumerate().map(|(n, l)| {
            let first = l.plan.from.as_ref().and_then(|c| place(n, c.seq));
            let Some((trip, at)) = &l.heard else { return vehicle::Run { first, ..Default::default() } };
            let calls = trip.calls.iter().map(|c| vehicle::Passing {
                seq: c.seq as i32,
                arr: arrival(c),
                dep: departure(c),
                skipped: c.skipped,
                stop: place(n, c.seq),
            });
            let position = trip.position.as_ref().map(|p| vehicle::Position {
                state: p.state,
                seq: p.seq as i32,
                next_seq: p.next_seq.map(|s| s as i32),
                frac: p.frac.into(),
                dep: p.dep.map(f64::from),
                arr: p.arr.map(f64::from),
                t: Some(p.t.into()),
                motion: p.way.as_ref().and_then(|w| w.motion).map(|m| crate::own::motion::HopMotion {
                    accel: m.accel.into(),
                    brake: m.brake.into(),
                    cruise: m.cruise.into(),
                    len_m: m.len_m.into(),
                }),
            });
            vehicle::Run { first, age: now - at, live: is_live(trip), position, calls: calls.collect() }
        });
        vehicle::Vehicle {
            now,
            engine_now: Some(when.engine),
            stops: stops
                .map(|(c, &km)| vehicle::Halt { km, arr: arrival(c), dep: departure(c), skipped: c.skipped })
                .collect(),
            legs: legs.collect(),
        }
        .place()
    }
}
fn riding(base: known::Live, r: &Ride, n: usize, now: f64) -> known::Live {
    let quay = |c: &pb::StopCall| c.quay.clone().unwrap_or_default();
    let (from, to) = (quay(r.from()), quay(r.to()));
    let platform = |q: &pb::Quay| {
        let uic = [&q.station_id, &q.sloid, &q.id].into_iter().find_map(|id| station_uic(id));
        (!q.label.is_empty()).then(|| format!("{}|{}", uic.as_ref().unwrap_or(&q.station_id), q.label))
    };
    let line = r.legs[0].plan.line.clone().unwrap_or_default();
    let first = &r.legs[0];
    let fresh = first.heard.as_ref().filter(|h| now - h.1 <= vehicle::FRESH_S).map(|h| &h.0);
    let seq = first.plan.from.as_ref().map_or(0, |c| c.seq);
    let measured = fresh.and_then(|t| t.live_info.as_ref()).is_some_and(|l| {
        // (kante.v1.ObservedKind: the departure, or both)
        l.observed_seq.is_some_and(|s| s > seq || s == seq && matches!(l.observed_kind, 2 | 3))
    });
    let has_forecast = r.from().live && r.from().dep.is_some() && r.from().aimed_dep.is_some();
    let edges = r.edges.clone().unwrap_or_default();
    known::Live {
        measured,
        forecast: has_forecast && fresh.is_some_and(is_live),
        onboard: first.plan.onboard,
        legs: r.legs.iter().enumerate().map(|(k, l)| leg(r, k, l)).collect(),
        cancelled: r.cancelled,
        skip_from: r.skips[0],
        skip_to: r.skips[1],
        key: format!("{n}|{}|{}", from.station_name, from.label),
        from: stands(r.from()),
        to: stands(r.to()),
        own: edges.own,
        others: edges.others,
        departure_key: platform(&from),
        arrival_key: platform(&to),
        line: Some(format!("{}|{}|{}", line.mode, line.category, line.name)),
        live: r.legs.iter().any(|l| l.heard.as_ref().is_some_and(|h| is_live(&h.0))),
        calls: r
            .stops
            .iter()
            .map(|c| known::Call {
                at: ms(arrival(c).or(departure(c))),
                dep: ms(departure(c)),
                skipped: c.skipped,
                station: Some(station(c).into()),
            })
            .collect(),
        ..base
    }
}
fn ms(t: Option<f64>) -> Option<f64> {
    t.map(|t| t * 1000.)
}
/// It is seen or foretold (kante.v1.LiveState).
fn is_live(t: &pb::Trip) -> bool {
    t.live_info.as_ref().is_some_and(|l| matches!(l.state, 1 | 2))
}
fn leg(r: &Ride, n: usize, l: &trip::RideLeg) -> known::Leg {
    let to = l.plan.to.clone().unwrap_or_default();
    let heard = l.heard.as_ref();
    // (with a train change one sits through, each ends where the next begins)
    let last = if n + 1 == r.legs.len() {
        Some(r.to())
    } else {
        heard.and_then(|h| h.0.calls.iter().find(|c| c.seq == to.seq))
    };
    known::Leg {
        key: l.plan.key(),
        to: to.seq as i32,
        cancelled: heard.map_or(l.plan.cancelled, |h| h.0.cancelled),
        stops: r
            .indices
            .iter()
            .filter(|x| x.leg == n)
            .map(|x| known::LegStop { seq: x.seq as i32, call: x.stop })
            .collect(),
        end: ms(arrival(last.unwrap_or(&to)).or(Some(0.))),
        heard: l.asked.map(|t| t * 1000.),
        live: heard.is_some_and(|h| is_live(&h.0)),
        planned_live: r.stops.iter().any(|c| c.live),
    }
}
