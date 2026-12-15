//! The leeway in a journey: what else does the same job as one of its parts.
//!
//! - **Other ways** of a ride ([`model::OtherWay`]): whatever else gets the traveller from where they are before the
//!   ride (the origin, or where the ride before left them) to where the journey goes on after it: the next ride's
//!   boarding point in time for it, or the destination within [`LAST_SLACK_S`] of the journey's arrival. Another
//!   line, a later vehicle of the same line, staying on the ride before a little longer and walking from there, or
//!   walking. From the Central to the Polyterrasse that is the Polybahn, tram 6 or 10, or the walk.
//! - **Change stops** ([`model::ChangeStop`]): every stop where the two rides of a change both call with time to
//!   change there. Where two lines share a stretch (the 70 and the 7 from Butzenstrasse to Renggerstrasse) the
//!   change works at any of its stops. Sent where the change works at two of them, or where the planned change is
//!   at one boarding point (the 7 and the 6 at the Central's bay A).
//!
//! Both keep the rest of the journey as it is, so each is the same journey done another way. The change itself is
//! judged as the router judges one: the walk between the two boarding points plus the traveller's extra change time.
//!
//! Where a change works at several stops, the journey changes at the best of them ([`App::prefer_change_stops`]):
//! the router changes at the first stop of the second ride where it can be caught, whatever the walk there and the
//! time it leaves. The best is one that leaves [`COMFORT_S`] to spare, then the one with the least walk (the same
//! boarding point first), then the one with the most time to spare: where the 70 and the 7 share Butzenstrasse
//! (two boarding points a minute apart) and Morgental (one), Morgental.
//!
//! A journey that is nothing but another way of a journey shown beside it — the same rides up to the last part and
//! a last part among that journey's other ways — is left out of the list ([`App::fold_other_ways`]): its way is
//! there, one tap down, instead of a second card that differs in the last five minutes.

use crate::model;
use crate::state::App;
use kante_core::time::{self, Date, Secs};
use kante_core::*;
use kante_raptor::{Journey, Leg};
use rustc_hash::FxHashMap;

/// The farthest walk between two stops an other way may take: to where it is boarded, or from where it is left.
const NEAR_WALK_S: i64 = 300;
/// The farthest walk a change stop other than the planned one may take, unless the planned one walks farther.
const CHANGE_WALK_S: i64 = 120;
/// Time to spare at a change that a delay of a minute or two does not break.
const COMFORT_S: i64 = 120;
/// How much later than the journey an other way of its last ride may arrive and still count as the same.
pub const LAST_SLACK_S: i64 = 240;
/// The most departures listed for one line between the same two stations, and the most lines.
const PER_GROUP: usize = 3;
const GROUPS: usize = 5;

/// What the plan's search was, for the other ways.
pub struct Leeway<'a> {
    /// The date the router's seconds count from.
    pub date: Date,
    pub footpaths: &'a Footpaths,
    pub speed: f32,
    pub margin: Secs,
    pub modes: u16,
    pub live: Option<&'a dyn LiveView>,
    /// The stops near the origin and near the destination, with the seconds the walk takes (none from on board).
    pub access: &'a [(StopIdx, Secs)],
    pub egress: &'a [(StopIdx, Secs)],
}

/// One ride of the router's journey.
#[derive(Clone, Copy)]
struct Ride {
    trip: TripIdx,
    date: Date,
    from: usize,
    to: usize,
    stay: bool,
    onboard: bool,
}

/// A stop two rides of a change share: the first ride's position there, the second's, the walk between the two, and
/// the time to spare (negative: the change does not work there).
#[derive(Clone, Copy, Debug, PartialEq)]
struct Shared {
    p: usize,
    q: usize,
    walk: i64,
    spare: i64,
    planned: bool,
}

/// How good a change stop is, the best least (see the module's docs).
fn change_rank(c: &Shared) -> (bool, i64, i64, usize) {
    (c.spare < COMFORT_S, c.walk, -c.spare.min(COMFORT_S), c.p)
}

/// Whether the change stops `all` (the stops the two rides share, [`App::shared_stops`]) are sent: where the change
/// works at two of them (the planned one counted), or the planned change is at one boarding point (`sa`, `sb`: the
/// two rides' stops).
fn sends_change_stops(all: &[Shared], sa: &[StopIdx], sb: &[StopIdx]) -> bool {
    let works = all.iter().filter(|c| c.spare >= 0 || c.planned).count();
    works >= 2 || all.iter().any(|c| c.planned && c.walk == 0 && sa[c.p] == sb[c.q])
}

/// The seated ride that leg `i` of `legs` is part of, as a region that keeps the rides inside it for its own feeds'
/// trips judges it (`kante_core::inland_ride`): from boarding a vehicle to getting off it, across every trip
/// stayed seated through.
struct SeatedRide {
    /// The flags of the call where it boards (none where it begins on board: that one is not judged).
    on: Option<u8>,
    /// The flags of the call where it gets off.
    off: u8,
    /// The trips it rides.
    trips: Vec<TripIdx>,
}

impl SeatedRide {
    fn of(tt: &Timetable, legs: &[Leg], i: usize) -> Self {
        let (mut a, mut b) = (i, i);
        while a > 0 && matches!(legs[a], Leg::Ride { stay_seated: true, .. }) {
            a -= 1;
        }
        while matches!(legs.get(b + 1), Some(Leg::Ride { stay_seated: true, .. })) {
            b += 1;
        }
        let flags = |l: &Leg, end: bool| match *l {
            Leg::Ride { trip, from_pos, to_pos, .. } => tt.pattern_flags(tt.trips[trip as usize].pattern)[if end { to_pos } else { from_pos } as usize],
            _ => 0,
        };
        let trips = legs[a..=b].iter().filter_map(|l| if let Leg::Ride { trip, .. } = *l { Some(trip) } else { None }).collect();
        SeatedRide { on: (!matches!(legs[a], Leg::Ride { onboard: true, .. })).then(|| flags(&legs[a], false)), off: flags(&legs[b], true), trips }
    }

    /// Whether a trip it rides is not of the own feeds of the region whose number calls with flags `f` have.
    fn foreign(&self, tt: &Timetable, f: u8) -> bool {
        self.trips.iter().any(|&t| tt.trip_foreign_to(t, inland_of(f)))
    }

    /// Whether getting off at a call with flags `f` instead (in its last trip) makes it one not offered.
    fn refuses_off(&self, tt: &Timetable, f: u8) -> bool {
        self.on.is_some_and(|b| inland_ride(b, f, self.foreign(tt, b)))
    }

    /// Whether boarding at a call with flags `f` instead (in its first trip) makes it one not offered.
    fn refuses_on(&self, tt: &Timetable, f: u8) -> bool {
        inland_ride(f, self.off, self.foreign(tt, f))
    }
}

/// A way considered: when you are where the journey goes on, when you set off, and what it is.
struct Way {
    at: i64,
    dep: i64,
    /// What tells two ways apart in the list: the kind, the line, where it is boarded and left (stations).
    group: (u8, String, u32, u32),
    out: model::OtherWay,
}

impl App {
    /// A trip's live arrival and departure at a position (unix), and whether it calls there today.
    fn live_arr(&self, trip: TripIdx, date: Date, pos: usize, live: Option<&dyn LiveView>) -> i64 {
        let l = live.and_then(|l| l.trip(date, trip));
        time::to_unix(date, self.tt.arr(trip, pos)) + l.map_or(0, |l| l.arr_delay_at(pos)) as i64
    }
    fn live_dep(&self, trip: TripIdx, date: Date, pos: usize, live: Option<&dyn LiveView>) -> i64 {
        let l = live.and_then(|l| l.trip(date, trip));
        time::to_unix(date, self.tt.dep(trip, pos)) + l.map_or(0, |l| l.dep_delay_at(pos)) as i64
    }
    fn skipped(&self, trip: TripIdx, date: Date, pos: usize, live: Option<&dyn LiveView>) -> bool {
        live.and_then(|l| l.trip(date, trip)).is_some_and(|l| l.is_skipped(pos))
    }
    fn call(&self, trip: TripIdx, date: Date, pos: usize, live: Option<&dyn LiveView>) -> model::StopCall {
        self.stop_call(trip, date, pos, live.and_then(|l| l.trip(date, trip)))
    }
    fn walk_s(&self, lw: &Leeway, a: StopIdx, b: StopIdx) -> Option<i64> {
        if a == b {
            return Some(0);
        }
        lw.footpaths.get(a, b).map(|(v, f)| walk_secs(v as f32, f as f32, lw.speed).ceil() as i64)
    }
    /// `s` and the stops within `limit` seconds' walk of it, with the walk.
    fn near(&self, lw: &Leeway, s: StopIdx, limit: i64) -> Vec<(StopIdx, i64)> {
        let mut v = vec![(s, 0)];
        for (t, var_m, fix_s) in lw.footpaths.from(s) {
            let w = walk_secs(var_m as f32, fix_s as f32, lw.speed).ceil() as i64;
            if t != s && w <= limit {
                v.push((t, w));
            }
        }
        v
    }

    /// Writes the other ways and the change stops into `out`, the API shape of the router's journey `j`.
    pub fn add_leeway(&self, j: &Journey, out: &mut model::Journey, lw: &Leeway) {
        let tt = &self.tt;
        let rides: Vec<Ride> = j
            .legs
            .iter()
            .filter_map(|l| match *l {
                Leg::Ride { trip, date, from_pos, to_pos, stay_seated, onboard, .. } => {
                    Some(Ride { trip, date, from: from_pos as usize, to: to_pos as usize, stay: stay_seated, onboard })
                }
                _ => None,
            })
            .collect();
        let at: Vec<usize> = out.legs.iter().enumerate().filter(|(_, l)| matches!(l, model::Leg::Ride(_))).map(|(i, _)| i).collect();
        if rides.len() != at.len() || rides.is_empty() {
            return;
        }
        // (each ride's leg in the router's journey, for `SeatedRide::of`)
        let leg_of: Vec<usize> = j.legs.iter().enumerate().filter(|(_, l)| matches!(l, Leg::Ride { .. })).map(|(i, _)| i).collect();
        let stops = |r: &Ride| tt.pattern_stops(tt.trips[r.trip as usize].pattern);
        let base = time::to_unix(lw.date, 0);
        // when the traveller leaves the origin (the router's access walk)
        let leave = j.legs.iter().find_map(|l| match *l {
            Leg::Access { dep, arr, .. } => Some((base + dep as i64, (arr - dep) as i64)),
            _ => None,
        });
        // the router's walk of the change after each ride (none after the last, or into a ride stayed seated on)
        let mut walks: Vec<i64> = Vec::new();
        for l in &j.legs {
            match *l {
                Leg::Ride { .. } => walks.push(0),
                Leg::Transfer { dep, arr, .. } => {
                    if let Some(w) = walks.last_mut() {
                        *w = (arr - dep) as i64;
                    }
                }
                _ => {}
            }
        }
        let n = rides.len();
        let mut ways: Vec<Vec<model::OtherWay>> = vec![Vec::new(); n];
        let mut changes: Vec<Vec<model::ChangeStop>> = vec![Vec::new(); n];
        for (i, r) in rides.iter().enumerate() {
            // a ride you are on, or one of a run you stay seated through, is no part to swap
            let in_run = r.stay || rides.get(i + 1).is_some_and(|x| x.stay);
            if !(r.onboard || in_run) {
                let before = i.checked_sub(1).map(|k| SeatedRide::of(tt, &j.legs, leg_of[k]));
                ways[i] = self.other_ways(lw, &rides, i, leave, base + j.arr as i64, before.as_ref());
            }
            if let Some(next) = rides.get(i + 1).filter(|x| !x.stay) {
                let ends = (SeatedRide::of(tt, &j.legs, leg_of[i]), SeatedRide::of(tt, &j.legs, leg_of[i + 1]));
                changes[i] = self.change_stops(lw, r, next, stops(r), stops(next), walks[i], &ends);
            }
        }
        for (k, &li) in at.iter().enumerate() {
            if let model::Leg::Ride(leg) = &mut out.legs[li] {
                leg.other_ways = std::mem::take(&mut ways[k]);
                leg.change_stops = std::mem::take(&mut changes[k]);
            }
        }
    }

    /// The other ways of ride `i` (see the module's docs). `journey_arr`: when the router has the journey arrive
    /// (unix), timed as the other ways are (the walks drawn for the API may take a little more or less).
    /// `before`: the seated ride before ([`SeatedRide`]).
    fn other_ways(&self, lw: &Leeway, rides: &[Ride], i: usize, leave: Option<(i64, i64)>, journey_arr: i64, before: Option<&SeatedRide>) -> Vec<model::OtherWay> {
        let tt = &self.tt;
        let last = i + 1 == rides.len();
        let pstops = |r: &Ride| tt.pattern_stops(tt.trips[r.trip as usize].pattern);

        // Where the traveller is before the ride: (stop, from when on they can board there, seconds walked to it)
        let prev = i.checked_sub(1).map(|k| rides[k]);
        let starts: Vec<(StopIdx, i64, i64)> = match prev {
            Some(p) => {
                let at = pstops(&p)[p.to];
                let t = self.live_arr(p.trip, p.date, p.to, lw.live) + lw.margin as i64;
                self.near(lw, at, NEAR_WALK_S).into_iter().map(|(s, w)| (s, t + w, w)).collect()
            }
            None => {
                let Some((dep, walked)) = leave else { return Vec::new() };
                let reach = walked + NEAR_WALK_S;
                lw.access.iter().filter(|&&(_, s)| (s as i64) <= reach).map(|&(s, secs)| (s, dep + secs as i64, secs as i64)).collect()
            }
        };
        if starts.is_empty() {
            return Vec::new();
        }
        // Where the journey goes on: stop → seconds from it until ready there (the walk, and before a ride the margin),
        // and by when.
        let (ends, by): (FxHashMap<StopIdx, i64>, i64) = if last {
            (lw.egress.iter().map(|&(s, secs)| (s, secs as i64)).collect(), journey_arr + LAST_SLACK_S)
        } else {
            let nx = rides[i + 1];
            let at = pstops(&nx)[nx.from];
            let m = lw.margin as i64;
            // (the stops around it, each timed walking to it: a footpath runs one way)
            let to_it = self.near(lw, at, NEAR_WALK_S).into_iter().filter_map(|(s, _)| self.walk_s(lw, s, at).filter(|&w| w <= NEAR_WALK_S).map(|w| (s, w + m)));
            (to_it.collect(), self.live_dep(nx.trip, nx.date, nx.from, lw.live))
        };
        let station = |s: StopIdx| tt.stops[s as usize].station;
        let mut found: Vec<Way> = Vec::new();

        // Other vehicles
        let ready: FxHashMap<StopIdx, (i64, i64)> = starts.iter().map(|&(s, t, w)| (s, (t, w))).collect();
        let first = starts.iter().map(|&(_, t, _)| t).min().unwrap_or(by);
        let ids: Vec<StopIdx> = starts.iter().map(|&(s, _, _)| s).collect();
        let base = time::to_unix(lw.date, 0);
        let others = |x: TripIdx| rides.iter().any(|y| y.trip == x);
        for ev in self.router.departures(&ids, lw.date, (first - base) as Secs, 300, lw.live) {
            let dep = base + ev.live_dep as i64;
            if dep > by {
                break;
            }
            let Some(&(ok_from, walk_to)) = ready.get(&ev.stop) else { continue };
            let trip = ev.trip;
            let pat = tt.trips[trip as usize].pattern;
            let line = &tt.lines[tt.patterns[pat as usize].line as usize];
            let pos = ev.pos as usize;
            if ev.cancelled || dep < ok_from || others(trip) || line.mode.bit() & lw.modes == 0 || tt.pattern_flags(pat)[pos] & FLAG_NO_PICKUP != 0 {
                continue;
            }
            // where it leaves the traveller soonest ready to go on
            let ps = tt.pattern_stops(pat);
            let flags = tt.pattern_flags(pat);
            let best = (pos + 1..ps.len())
                .filter(|&k| flags[k] & FLAG_NO_DROPOFF == 0 && !inland_ride(flags[pos], flags[k], tt.trip_foreign_to(trip, inland_of(flags[pos]))) && !self.skipped(trip, ev.date, k, lw.live))
                .filter_map(|k| ends.get(&ps[k]).map(|&w| (self.live_arr(trip, ev.date, k, lw.live) + w, k, w)))
                .min();
            let Some((at, k, walk_from)) = best.filter(|&(at, _, _)| at <= by) else { continue };
            let board = self.call(trip, ev.date, pos, lw.live);
            let alight = self.call(trip, ev.date, k, lw.live);
            let badge = self.line_badge(trip);
            found.push(Way {
                at,
                dep,
                group: (0, format!("{}|{}", badge.category, badge.name), station(ps[pos]), station(ps[k])),
                out: model::OtherWay {
                    kind: "ride",
                    line: Some(badge),
                    headsign: Some(tt.str(tt.trips[trip as usize].headsign).to_string()),
                    trip_id: Some(tt.trip_gtfs_id(trip).to_string()),
                    service_date: Some(time::fmt_date(ev.date)),
                    board: Some(board),
                    alight: Some(alight),
                    walk_s: walk_to + walk_from - if last { 0 } else { lw.margin as i64 },
                    dep,
                    arr: at,
                },
            });
        }

        if let (None, false, Some((leave_at, _))) = (prev, last, leave) {
            // Walking from the origin to the next ride instead (the walk all the way is the plan's `walkOnly`)
            let walk = lw.access.iter().filter_map(|&(s, secs)| ends.get(&s).map(|&w| (secs as i64 + w, secs as i64, w))).min();
            if let Some((w, access, on)) = walk.filter(|&(w, _, _)| leave_at + w <= by) {
                // (an access time holds a short wait at the stop, as the access walk drawn leaves out: not walking)
                let walk_s = access - access.min(crate::state::ACCESS_BUFFER_S as i64) + on - lw.margin as i64;
                found.push(Way {
                    at: leave_at + w,
                    dep: leave_at,
                    group: (2, String::new(), 0, 0),
                    out: model::OtherWay { kind: "walk", line: None, headsign: None, trip_id: None, service_date: None, board: None, alight: None, walk_s, dep: leave_at, arr: leave_at + w },
                });
            }
        }
        if let Some(p) = prev {
            let ps = pstops(&p);
            let flags = tt.pattern_flags(tt.trips[p.trip as usize].pattern);
            // Staying on the ride before, and walking on from a later stop of it
            let stay = (p.to + 1..ps.len())
                .filter(|&k| flags[k] & FLAG_NO_DROPOFF == 0 && !before.is_some_and(|b| b.refuses_off(tt, flags[k])) && !self.skipped(p.trip, p.date, k, lw.live))
                .filter_map(|k| ends.get(&ps[k]).map(|&w| (self.live_arr(p.trip, p.date, k, lw.live) + w, k, w)))
                .min();
            if let Some((at, k, w)) = stay.filter(|&(at, _, _)| at <= by) {
                let alight = self.call(p.trip, p.date, k, lw.live);
                let off = self.live_arr(p.trip, p.date, k, lw.live);
                found.push(Way {
                    at,
                    dep: off,
                    group: (1, String::new(), station(ps[k]), 0),
                    out: model::OtherWay {
                        kind: "stay",
                        line: Some(self.line_badge(p.trip)),
                        headsign: Some(tt.str(tt.trips[p.trip as usize].headsign).to_string()),
                        trip_id: Some(tt.trip_gtfs_id(p.trip).to_string()),
                        service_date: Some(time::fmt_date(p.date)),
                        board: None,
                        alight: Some(alight),
                        walk_s: w - if last { 0 } else { lw.margin as i64 },
                        dep: off,
                        arr: at,
                    },
                });
            }
            // Walking from where the ride before stops
            let off = self.live_arr(p.trip, p.date, p.to, lw.live);
            if let Some(&w) = ends.get(&ps[p.to]) {
                let at = off + w;
                let walk = w - if last { 0 } else { lw.margin as i64 };
                if walk > 0 && at <= by {
                    found.push(Way {
                        at,
                        dep: off,
                        group: (2, String::new(), 0, 0),
                        out: model::OtherWay { kind: "walk", line: None, headsign: None, trip_id: None, service_date: None, board: None, alight: None, walk_s: walk, dep: off, arr: at },
                    });
                }
            }
        }

        // Soonest there first; a few departures of each line, a few lines
        found.sort_by_key(|w| (w.at, w.dep));
        let mut groups: Vec<((u8, String, u32, u32), usize)> = Vec::new();
        let mut kept = Vec::new();
        for w in found {
            match groups.iter().position(|(g, _)| *g == w.group) {
                Some(g) if groups[g].1 >= PER_GROUP => continue,
                Some(g) => groups[g].1 += 1,
                None if groups.len() >= GROUPS => continue,
                None => groups.push((w.group, 1)),
            }
            kept.push(w.out);
        }
        kept
    }

    /// The stops the rides `a` and `b` share, in `a`'s order, with the time to spare for the change at each; the
    /// planned one among them. `planned_walk`: the router's walk of the planned change. `ends`: the seated rides `a`
    /// ends and `b` begins ([`SeatedRide`]): no change at a stop that makes either one the timetable does not offer.
    #[allow(clippy::too_many_arguments)]
    fn shared_stops(&self, lw: &Leeway, a: &Ride, b: &Ride, sa: &[StopIdx], sb: &[StopIdx], planned_walk: i64, ends: &(SeatedRide, SeatedRide)) -> Vec<Shared> {
        let tt = &self.tt;
        let fa = tt.pattern_flags(tt.trips[a.trip as usize].pattern);
        let fb = tt.pattern_flags(tt.trips[b.trip as usize].pattern);
        let limit = planned_walk.max(CHANGE_WALK_S);
        let mut out = Vec::new();
        // (on board, the next stop is one to get off at too)
        let first = if a.onboard { a.from } else { a.from + 1 };
        for p in first..sa.len() {
            if fa[p] & FLAG_NO_DROPOFF != 0 || self.skipped(a.trip, a.date, p, lw.live) {
                continue;
            }
            let planned = p == a.to;
            if !planned && ends.0.refuses_off(tt, fa[p]) {
                continue;
            }
            let off = self.live_arr(a.trip, a.date, p, lw.live);
            let spare = |q: usize, walk: i64| self.live_dep(b.trip, b.date, q, lw.live) - off - walk - lw.margin as i64;
            // the boarding point of `b` best for the change, as the stops are ranked (the planned one, walked as
            // planned, at the planned stop)
            let best = match planned {
                true => Some(Shared { p, q: b.from, walk: planned_walk, spare: spare(b.from, planned_walk), planned }),
                false => (0..b.to)
                    .filter(|&q| fb[q] & FLAG_NO_PICKUP == 0 && !ends.1.refuses_on(tt, fb[q]) && !self.skipped(b.trip, b.date, q, lw.live))
                    .filter_map(|q| self.walk_s(lw, sa[p], sb[q]).filter(|&w| w <= limit).map(|walk| Shared { p, q, walk, spare: spare(q, walk), planned }))
                    .min_by_key(|c| (c.spare < 0, change_rank(c))),
            };
            out.extend(best);
        }
        out
    }

    /// The stops the rides `a` and `b` share (see the module's docs), with the time to spare for the change at each
    /// (negative: it does not work there): none unless the change works at two of them, or the planned change is at
    /// one boarding point (nothing to walk: the two lines meet there).
    #[allow(clippy::too_many_arguments)]
    fn change_stops(&self, lw: &Leeway, a: &Ride, b: &Ride, sa: &[StopIdx], sb: &[StopIdx], planned_walk: i64, ends: &(SeatedRide, SeatedRide)) -> Vec<model::ChangeStop> {
        let all = self.shared_stops(lw, a, b, sa, sb, planned_walk, ends);
        if !sends_change_stops(&all, sa, sb) {
            return Vec::new();
        }
        all.iter()
            .map(|c| model::ChangeStop {
                alight: self.call(a.trip, a.date, c.p, lw.live),
                board: self.call(b.trip, b.date, c.q, lw.live),
                walk_s: c.walk,
                spare_s: c.spare,
                planned: c.planned,
            })
            .collect()
    }

    /// The router's journey `j` in the API shape (`shape`), each change at the best stop where it works, with the
    /// other ways and change stops. The changes stay where the router has them when a moved one is missed as drawn,
    /// or leaves less than the traveller's extra change time (a walk drawn longer than its footpath's time).
    pub fn with_leeway(&self, j: &Journey, lw: &Leeway, shape: impl Fn(&Journey) -> model::Journey) -> model::Journey {
        let mut moved = j.clone();
        let (j, mut out) = match self.prefer_change_stops(&mut moved, lw) {
            true => {
                let o = shape(&moved);
                // (missed, or leaving less than the traveller's extra change time)
                let short = o.legs.iter().any(|l| matches!(l, model::Leg::Walk(w) if w.kind == "transfer" && w.slack_s.is_some_and(|s| s < 0)));
                match short || o.alerts.iter().any(|a| a.kind == "missed-connection") {
                    true => (j, shape(j)),
                    false => (&moved, o),
                }
            }
            false => (j, shape(j)),
        };
        self.add_leeway(j, &mut out, lw);
        out
    }

    /// Moves each change of the router's journey `j` to the best stop where it works (see the module's docs). The
    /// rest of the journey stays as it is: the rides are the same vehicles, boarded first and left last where they
    /// were. Whether it moved one.
    pub fn prefer_change_stops(&self, j: &mut Journey, lw: &Leeway) -> bool {
        let mut moved = false;
        let tt = &self.tt;
        let base = time::to_unix(lw.date, 0);
        for i in 0..j.legs.len().saturating_sub(2) {
            let (
                Leg::Ride { trip: ta, date: da, from_pos: fa, to_pos: ta_to, stay_seated: sa_stay, onboard: oa, .. },
                // (a guaranteed connection is the feed's: it stays where it is)
                Leg::Transfer { dep: wd, arr: wa, guaranteed: false, .. },
                Leg::Ride { trip: tb, date: db, from_pos: fb, to_pos: tb_to, stay_seated: false, onboard: ob, .. },
            ) = (j.legs[i], j.legs[i + 1], j.legs[i + 2])
            else {
                continue;
            };
            let a = Ride { trip: ta, date: da, from: fa as usize, to: ta_to as usize, stay: sa_stay, onboard: oa };
            let b = Ride { trip: tb, date: db, from: fb as usize, to: tb_to as usize, stay: false, onboard: ob };
            let sa = tt.pattern_stops(tt.trips[ta as usize].pattern);
            let sb = tt.pattern_stops(tt.trips[tb as usize].pattern);
            let ends = (SeatedRide::of(tt, &j.legs, i), SeatedRide::of(tt, &j.legs, i + 2));
            let shared = self.shared_stops(lw, &a, &b, sa, sb, (wa - wd) as i64, &ends);
            // (a change that does not work is never chosen, the planned one included)
            let Some(best) = shared.iter().filter(|c| c.spare >= 0).min_by_key(|c| change_rank(c)).copied() else { continue };
            if best.planned {
                continue;
            }
            let off = (self.live_arr(ta, da, best.p, lw.live) - base) as Secs;
            let (from, to) = (sa[best.p], sb[best.q]);
            let (var_m, fix_s) = if from == to { (0, 0) } else { lw.footpaths.get(from, to).unwrap_or((0, 0)) };
            if let Leg::Ride { to_pos, arr, .. } = &mut j.legs[i] {
                (*to_pos, *arr) = (best.p as u16, off);
            }
            j.legs[i + 1] = Leg::Transfer { from, to, dep: off, arr: off + best.walk as Secs, var_m, fix_s, guaranteed: false };
            if let Leg::Ride { from_pos, dep, .. } = &mut j.legs[i + 2] {
                (*from_pos, *dep) = (best.q as u16, (self.live_dep(tb, db, best.q, lw.live) - base) as Secs);
            }
            moved = true;
        }
        moved
    }

    /// Leaves out the journeys that are only another way of one shown beside it (see the module's docs): one that
    /// arrives later than it (or as soon, with no fewer changes) and whose last part is among its other ways.
    pub fn fold_other_ways(journeys: &mut Vec<model::Journey>) {
        let rides = |j: &model::Journey| -> Vec<(String, String, u16, u16)> {
            j.legs
                .iter()
                .filter_map(|l| match l {
                    model::Leg::Ride(r) => Some((r.trip_id.clone(), r.service_date.clone(), r.from.seq, r.to.seq)),
                    _ => None,
                })
                .collect()
        };
        let all: Vec<_> = journeys.iter().map(rides).collect();
        let mut gone = vec![false; journeys.len()];
        for x in 0..journeys.len() {
            if gone[x] || all[x].is_empty() {
                continue;
            }
            let model::Leg::Ride(lastx) = journeys[x].legs.iter().rev().find(|l| matches!(l, model::Leg::Ride(_))).unwrap() else { unreachable!() };
            let ways = &lastx.other_ways;
            let rx = &all[x];
            let n = rx.len();
            for y in 0..journeys.len() {
                if y == x || gone[y] {
                    continue;
                }
                let (jx, jy) = (&journeys[x], &journeys[y]);
                if !(jy.arr > jx.arr || (jy.arr == jx.arr && jy.transfers >= jx.transfers)) {
                    continue;
                }
                let ry = &all[y];
                let same = |k: usize| rx[k] == ry[k];
                let covered = ways.iter().any(|w| match w.kind {
                    // the same rides, the last one by another vehicle boarded where that way boards it
                    "ride" => {
                        ry.len() == n
                            && (0..n - 1).all(same)
                            && w.trip_id.as_deref() == Some(ry[n - 1].0.as_str())
                            && w.service_date.as_deref() == Some(ry[n - 1].1.as_str())
                            && w.board.as_ref().map(|b| b.seq) == Some(ry[n - 1].2)
                            && w.alight.as_ref().map(|a| a.seq) == Some(ry[n - 1].3)
                    }
                    // the rides before the last, the one before it ridden on to where that way gets off
                    "stay" => {
                        n >= 2
                            && ry.len() == n - 1
                            && (0..n - 2).all(same)
                            && (rx[n - 2].0.as_str(), rx[n - 2].1.as_str(), rx[n - 2].2) == (ry[n - 2].0.as_str(), ry[n - 2].1.as_str(), ry[n - 2].2)
                            && w.alight.as_ref().map(|a| a.seq) == Some(ry[n - 2].3)
                    }
                    // the rides before the last, and a walk
                    _ => ry.len() == n - 1 && (0..n - 1).all(same),
                });
                if covered {
                    gone[y] = true;
                }
            }
        }
        let mut k = 0;
        journeys.retain(|_| {
            k += 1;
            !gone[k - 1]
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn call(seq: u16, t: i64) -> model::StopCall {
        model::StopCall {
            seq,
            quay: model::Quay {
                id: String::new(),
                sloid: String::new(),
                station_id: String::new(),
                station_name: String::new(),
                label: String::new(),
                sectors: None,
                noun: "edge",
                lat: 0.0,
                lon: 0.0,
                precision: "edge",
                level: None,
                side: None,
                access: None,
                modes: Vec::new(),
                station_number: None,
            },
            arr: Some(t),
            dep: Some(t),
            arr_delay_s: None,
            dep_delay_s: None,
            planned_label: None,
            skipped: false,
            on_request: false,
            occupancy: None,
            live: false,
        }
    }
    fn ride(trip: &str, from: u16, to: u16) -> model::Leg {
        model::Leg::Ride(model::RideLeg {
            line: model::LineBadge { name: trip.into(), category: "T".into(), mode: "tram", ..Default::default() },
            headsign: String::new(),
            number: None,
            trip_id: trip.into(),
            service_date: "2026-12-03".into(),
            from: call(from, 0),
            to: call(to, 0),
            intermediate: Vec::new(),
            geometry: Vec::new(),
            path: Vec::new(),
            path_at: Vec::new(),
            straight_hops: Vec::new(),
            stay_on_board: false,
            onboard: false,
            headway_s: None,
            cancelled: false,
            live: "timetable",
            towards: None,
            bearing: None,
            other_ways: Vec::new(),
            change_stops: Vec::new(),
            bikes: 0,
            feed: String::new(),
        })
    }
    fn journey(arr: i64, transfers: u8, legs: Vec<model::Leg>) -> model::Journey {
        model::Journey { id: format!("{arr}-{transfers}"), dep: 0, arr, duration_s: arr, transfers, walk_s: 0, walk_m: 0, legs, alerts: Vec::new() }
    }
    fn way(kind: &'static str, trip: Option<&str>, board: Option<u16>, alight: Option<u16>) -> model::OtherWay {
        model::OtherWay {
            kind,
            line: None,
            headsign: None,
            trip_id: trip.map(Into::into),
            service_date: trip.map(|_| "2026-12-03".into()),
            board: board.map(|s| call(s, 0)),
            alight: alight.map(|s| call(s, 0)),
            walk_s: 0,
            dep: 0,
            arr: 0,
        }
    }
    fn with_ways(mut j: model::Journey, ways: Vec<model::OtherWay>) -> model::Journey {
        if let Some(model::Leg::Ride(r)) = j.legs.iter_mut().rev().find(|l| matches!(l, model::Leg::Ride(_))) {
            r.other_ways = ways;
        }
        j
    }

    fn shared(p: usize, walk: i64, spare: i64) -> Shared {
        Shared { p, q: p, walk, spare, planned: false }
    }
    fn best(c: &[Shared]) -> usize {
        c.iter().filter(|c| c.spare >= 0).min_by_key(|c| change_rank(c)).unwrap().p
    }

    // A coach of another feed (calls 1 and 2 inside a region that keeps its inland rides) that goes on as a second
    // trip (call 1 inside); a train of the region's own.
    #[test]
    fn a_seated_ride_is_judged_whole() {
        const IN: u8 = 1 << FLAG_INLAND_SHIFT;
        let mut tt = Timetable::default();
        tt.feeds = vec![Feed { id: "ch".into(), ..Default::default() }, Feed { id: "delfi".into(), ..Default::default() }];
        tt.patterns = vec![
            Pattern { line: 0, stops_off: 0, n_stops: 3, trips_off: 0, n_trips: 1, marks: PATTERN_INLAND },
            Pattern { line: 0, stops_off: 3, n_stops: 3, trips_off: 1, n_trips: 1, marks: PATTERN_INLAND },
            Pattern { line: 0, stops_off: 6, n_stops: 2, trips_off: 2, n_trips: 1, marks: PATTERN_INLAND },
        ]
        .into();
        tt.pattern_flags = vec![0, IN, IN, IN, IN, 0, IN, IN].into();
        // the coach and its second trip are another feed's (DELFI's), the train the region's own
        let trip = |pattern, feed| Trip { pattern, service: 0, headsign: 0, short_name: 0, gtfs_id: 0, sjyid: 0, headway_s: 0, flags: 0, feed };
        tt.trips = vec![trip(0, 1), trip(1, 1), trip(2, 0)].into();
        let ride = |trip, from_pos, to_pos, stay_seated, onboard| Leg::Ride { trip, date: 0, from_pos, to_pos, dep: 0, arr: 0, stay_seated, onboard };
        let walk = Leg::Transfer { from: 0, to: 0, dep: 0, arr: 0, var_m: 0, fix_s: 0, guaranteed: false };
        // on abroad, seated into the second trip, off inside; then the train inside: each offered, and the first
        // could be left at any call inside
        let legs = [ride(0, 0, 2, false, false), ride(1, 0, 1, true, false), walk, ride(2, 0, 1, false, false)];
        let first = SeatedRide::of(&tt, &legs, 1);
        assert_eq!((first.on, first.off, &first.trips[..]), (Some(0), IN, &[0, 1][..]));
        assert!(!first.refuses_off(&tt, IN));
        let train = SeatedRide::of(&tt, &legs, 3);
        assert_eq!((train.on, train.off), (Some(IN), IN));
        assert!(!train.refuses_off(&tt, IN) && !train.refuses_on(&tt, IN));
        // on inside, seated on, off abroad: offered; not off inside instead, in either trip
        let legs = [ride(0, 1, 2, false, false), ride(1, 0, 2, true, false)];
        let r = SeatedRide::of(&tt, &legs, 0);
        assert_eq!((r.on, r.off), (Some(IN), 0));
        assert!(!inland_ride(IN, r.off, r.foreign(&tt, IN)) && r.refuses_off(&tt, IN));
        // off inside: not boarded inside instead
        let r = SeatedRide::of(&tt, &[ride(1, 0, 1, false, false)], 0);
        assert!(r.refuses_on(&tt, IN) && !r.refuses_on(&tt, 0));
        // found in the vehicle: not judged
        assert_eq!(SeatedRide::of(&tt, &[ride(0, 1, 2, false, true)], 0).on, None);
    }

    // The 70 and the 7 share Butzenstrasse (bus and tram a minute's walk apart), Morgental and Renggerstrasse
    #[test]
    fn a_change_with_time_to_spare_stays_at_one_boarding_point() {
        // the 11:20 bus: the router changes at Butzenstrasse, the first stop where the 7 can be caught
        assert_eq!(best(&[shared(8, 60, 240), shared(9, 0, 300), shared(10, 0, 360)]), 9);
    }
    #[test]
    fn a_tight_change_goes_where_it_leaves_more_time() {
        // the 11:10 bus: the 7 leaves Morgental as the 70 gets there, Renggerstrasse a minute later
        assert_eq!(best(&[shared(8, 60, -60), shared(9, 0, 0), shared(10, 0, 60)]), 10);
    }
    #[test]
    fn time_to_spare_comes_before_a_shorter_walk() {
        assert_eq!(best(&[shared(8, 0, 30), shared(9, 90, 200)]), 9);
        // and once there is enough, more of it counts for nothing
        assert_eq!(best(&[shared(8, 0, 130), shared(9, 0, 600)]), 8);
    }

    // The 7 and the 6 at the Central's bay A; the 70 and the 7 at Butzenstrasse (bus and tram a minute's walk apart)
    #[test]
    fn change_stops_are_sent_for_two_working_stops_or_one_boarding_point() {
        let planned = |p: usize, q: usize, walk: i64| Shared { p, q, walk, spare: 66, planned: true };
        let missed = |p: usize, q: usize| Shared { p, q, walk: 0, spare: -60, planned: false };
        // the 7 → the 6 at bay A, the only stop where it works: the two lines side by side
        assert!(sends_change_stops(&[planned(3, 0, 0)], &[10, 11, 12, 20], &[20, 21]));
        // and with the stop after, where the 6 has left by then
        assert!(sends_change_stops(&[planned(3, 0, 0), missed(4, 1)], &[10, 11, 12, 20, 21], &[20, 21, 22]));
        // the 70 → the 7 at Butzenstrasse, a walk from the bus stop to the tram stop: nothing to draw side by side
        assert!(!sends_change_stops(&[planned(3, 0, 60)], &[10, 11, 12, 30], &[31, 32]));
        assert!(!sends_change_stops(&[planned(3, 0, 60), missed(4, 1)], &[10, 11, 12, 30, 32], &[31, 32, 33]));
        // no walk, but not one boarding point (a footpath of no time)
        assert!(!sends_change_stops(&[planned(3, 0, 0)], &[10, 11, 12, 30], &[31, 32]));
        // two stops where it works: sent, walked or not
        assert!(sends_change_stops(&[planned(3, 0, 60), Shared { p: 4, q: 1, walk: 0, spare: 120, planned: false }], &[10, 11, 12, 30, 32], &[31, 32, 33]));
        assert!(!sends_change_stops(&[], &[], &[]));
    }

    // 70 → 7 → Polybahn, beside 70 → 7 → tram 6, 70 → 7 on to Haldenegg and a walk, and 70 → 7 and a walk: the three
    // are the Polybahn journey's other ways, so it is shown alone
    #[test]
    fn a_journey_that_is_another_way_of_one_beside_it_is_folded_into_it() {
        let poly = with_ways(
            journey(100, 2, vec![ride("70", 0, 9), ride("7", 2, 14), ride("poly", 0, 1)]),
            vec![way("ride", Some("6"), Some(4), Some(5)), way("stay", Some("7"), None, Some(15)), way("walk", None, None, None)],
        );
        let tram6 = journey(160, 2, vec![ride("70", 0, 9), ride("7", 2, 14), ride("6", 4, 5)]);
        let stay = journey(200, 1, vec![ride("70", 0, 9), ride("7", 2, 15)]);
        let walk = journey(220, 1, vec![ride("70", 0, 9), ride("7", 2, 14)]);
        let other = journey(300, 1, vec![ride("S4", 0, 3), ride("3", 1, 8)]);
        let mut js = vec![poly, tram6, stay, walk, other];
        App::fold_other_ways(&mut js);
        assert_eq!(js.iter().map(|j| j.arr).collect::<Vec<_>>(), vec![100, 300]);
    }

    #[test]
    fn a_journey_that_arrives_sooner_is_never_folded_into_a_slower_one() {
        let slow = with_ways(journey(200, 1, vec![ride("70", 0, 9), ride("7", 2, 14)]), vec![way("ride", Some("6"), Some(2), Some(5))]);
        let fast = journey(150, 1, vec![ride("70", 0, 9), ride("6", 2, 5)]);
        let mut js = vec![slow, fast];
        App::fold_other_ways(&mut js);
        assert_eq!(js.len(), 2);
    }

    #[test]
    fn the_same_vehicle_left_elsewhere_keeps_a_journey_apart() {
        let a = with_ways(journey(100, 1, vec![ride("70", 0, 9), ride("7", 2, 14)]), vec![way("ride", Some("6"), Some(2), Some(5))]);
        // the 6 from the same stop, but on to the stop after
        let b = journey(160, 1, vec![ride("70", 0, 9), ride("6", 2, 6)]);
        let mut js = vec![a, b];
        App::fold_other_ways(&mut js);
        assert_eq!(js.len(), 2);
    }

    #[test]
    fn a_different_ride_before_keeps_a_journey_apart() {
        let a = with_ways(journey(100, 1, vec![ride("70", 0, 9), ride("7", 2, 14)]), vec![way("ride", Some("6"), Some(2), Some(5))]);
        // the next 70, then the 6: not the same journey
        let b = journey(160, 1, vec![ride("70b", 0, 9), ride("6", 2, 5)]);
        let mut js = vec![a, b];
        App::fold_other_ways(&mut js);
        assert_eq!(js.len(), 2);
    }
}
