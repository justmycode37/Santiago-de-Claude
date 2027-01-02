//! A journey that somebody sent or kept, put together again from its rides: these trains and no others, whatever a search of today would find.
//! docs/shared-trips.md
use super::*;
use kante_core::FLAG_NO_DROPOFF;
use kante_share::{same_line, Ride as Named};

/// A ride whose time is another one since a new timetable: at most so much earlier or later.
const MOVED_S: i64 = 15 * 60;
/// (more than ever leave one station in twice that time)
const DEPARTURES: usize = 2000;
/// As far as anybody walks between two rides, where the timetable's own ways do not go.
const FAR_CHANGE_S: Secs = 3600;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Known {
    pub trip: TripIdx,
    pub date: Date,
    pub from: u16,
    pub to: u16,
}
/// A ride that was found: when it leaves by this timetable, and whether it still is of its line.
type Found = (Known, i64, bool);
/// The rides asked for as this timetable has them.
#[derive(Clone, Debug, Default)]
pub struct Wanted {
    /// None: one of them runs no more.
    pub rides: Option<Vec<Known>>,
    /// The same as `choose::rides_of` writes them.
    pub all: Option<String>,
    pub changes: Vec<pb::WantedChange>,
}

/// From an end to each stop, and to those of its own station.
type Walks<'a> = [&'a [(StopIdx, Secs)]; 2];
/// What a journey is put together from besides its rides: where it begins and ends, and what `plan_within` has found out about the walks there.
pub(super) struct Ends<'a> {
    pub from: (&'a WalkEnd, Option<StationIdx>),
    pub to: (&'a WalkEnd, Option<StationIdx>),
    pub access: Walks<'a>,
    pub egress: Walks<'a>,
    pub vias: &'a [ViaEnd],
    /// Of each via, to it and on from it.
    pub walks: Vec<[Walks<'a>; 2]>,
    /// From the start to the first via, and from the last to the end.
    pub direct: (Option<Secs>, Option<Secs>),
    pub profile: &'a WalkProfile,
}
fn in_lists(lists: &[&[(StopIdx, Secs)]; 2], s: StopIdx) -> Option<Secs> {
    lists.iter().flat_map(|l| l.iter()).filter(|w| w.0 == s).map(|w| w.1).min()
}

impl App {
    /// The ride of that name in this timetable. `before`: the one one comes with. It leaves after that, where it is not the very minute.
    pub fn known_ride(&self, ride: &Named, before: Option<&Known>) -> Option<Found> {
        let station = |id: &str| self.station_by_id(id.strip_prefix("st:")?);
        let (from, to, asked) = (station(&ride.from)?, station(&ride.to)?, i64::from(ride.dep) / 60 * 60);
        let (date, secs) = time::from_unix(asked - MOVED_S);
        if !(self.tt.start_date - 1..=self.tt.end_date() + 1).contains(&date) {
            return None;
        }
        // (where a vehicle goes on as another trip one stays seated, though nobody may get off or on there)
        let gets_there = |trip: TripIdx, pos: u16| {
            let flags = self.tt.pattern_flags(self.tt.trips[trip as usize].pattern);
            let stops = self.trip_stops(trip);
            let goes_on = |p: usize| p + 1 == stops.len() && !self.tt.continuations_from(trip).is_empty();
            (pos as usize + 1..stops.len())
                .find(|&p| self.stop_station(stops[p]) == to && (flags[p] & FLAG_NO_DROPOFF == 0 || goes_on(p)))
                .map(|p| p as u16)
        };
        let is_line = |trip: TripIdx| same_line(line_of(&self.line_badge(trip)), &ride.line);
        let seated = before.and_then(|a| {
            let next = self.tt.continuations_from(a.trip).iter().filter(|c| is_line(c.to)).flat_map(|c| {
                let day = move |d: i32| Known { trip: c.to, date: a.date + d as Date, from: 0, to: 0 };
                [0, 1, -1].map(day)
            });
            next.filter(|b| self.stop_station(self.trip_stops(b.trip)[0]) == from && self.goes_on(a, b))
                .find_map(|b| Some((Known { to: gets_there(b.trip, 0)?, ..b }, self.leaves(&b), true)))
                .filter(|(_, dep, _)| (dep / 60 * 60 - asked).abs() <= MOVED_S)
        });
        let after = before.map_or(i64::MIN, |k| self.arrives(k));
        let near: Vec<Found> = self
            .router
            .departures(&self.tt.stations[from as usize].stops, date, secs, DEPARTURES, None)
            .into_iter()
            .map(|e| (time::to_unix(date, e.dep), e))
            .take_while(|(dep, _)| *dep < asked + MOVED_S + 60)
            .filter_map(|(dep, e)| {
                let known = Known { trip: e.trip, date: e.date, from: e.pos, to: gets_there(e.trip, e.pos)? };
                Some((known, dep, is_line(e.trip)))
            })
            .collect();
        let of_minute = |line: bool| {
            let mut is = near.iter().filter(move |(_, dep, fits)| dep / 60 * 60 == asked && (*fits || !line));
            (is.next(), is.next())
        };
        let moved = || {
            near.iter().filter(|(_, dep, fits)| *fits && *dep >= after).min_by_key(|(_, dep, _)| (dep - asked).abs())
        };
        // (a line may have been given another name: its train is known by the minute, if it is the only one)
        let alone = || match of_minute(false) {
            (Some(one), None) => Some(one),
            _ => None,
        };
        let on_time = seated.filter(|f| f.1 / 60 * 60 == asked).or(of_minute(true).0.copied());
        on_time.or(seated).or_else(|| moved().or_else(alone).copied())
    }

    pub fn wanted(&self, rides: &[Named]) -> Wanted {
        let (mut known, mut changes, mut last) = (Vec::new(), Vec::new(), None);
        for r in rides {
            let found = self.known_ride(r, last.as_ref());
            last = found.map(|(k, ..)| k).or(last);
            if found.is_none_or(|(_, dep, of_line)| dep / 60 != i64::from(r.dep) / 60 || !of_line) {
                let station = r.from.strip_prefix("st:").and_then(|id| self.station_by_id(id));
                changes.push(pb::WantedChange {
                    stop: station.map_or_else(String::new, |s| self.tt.stations[s as usize].name.clone()),
                    dep: r.dep,
                    dep_now: found.map(|(_, dep, _)| wire::ts(dep)),
                    line_now: found.filter(|f| !f.2).map(|(k, ..)| line_of(&self.line_badge(k.trip)).to_string()),
                });
            }
            known.push(found.map(|(k, ..)| k));
        }
        let name =
            |k: &Known| format!("{}|{}|{}|{}", self.tt.trip_gtfs_id(k.trip), time::fmt_date(k.date), k.from, k.to);
        let rides: Option<Vec<Known>> = known.into_iter().collect();
        Wanted { all: rides.as_ref().map(|r| r.iter().map(name).collect::<Vec<_>>().join(" ")), rides, changes }
    }
    fn leaves(&self, k: &Known) -> i64 {
        time::to_unix(k.date, self.tt.dep(k.trip, k.from as usize))
    }
    fn arrives(&self, k: &Known) -> i64 {
        time::to_unix(k.date, self.tt.arr(k.trip, k.to as usize))
    }

    /// One trip that goes on as another: one stays seated.
    pub fn goes_on(&self, a: &Known, b: &Known) -> bool {
        b.from == 0
            && a.to as usize + 1 == self.trip_stops(a.trip).len()
            && self.tt.trip_active(b.trip, b.date)
            && (0..=i64::from(kante_raptor::MAX_CONT_GAP)).contains(&(self.leaves(b) - self.arrives(a)))
            && self
                .tt
                .continuations_from(a.trip)
                .iter()
                .any(|c| c.to == b.trip && (c.service == NONE || self.tt.service_active(c.service, a.date)))
    }

    /// None: one cannot walk what has to be walked for it.
    pub(super) fn put_together(&self, rides: &[Known], ends: &Ends, lw: &Leeway) -> Option<Journey> {
        let base = time::to_unix(lw.date, 0);
        let dep = |k: &Known| (self.live_dep(k.trip, k.date, k.from as usize, lw.live) - base) as Secs;
        let arr = |k: &Known| (self.live_arr(k.trip, k.date, k.to as usize, lw.live) - base) as Secs;
        let board = |k: &Known| self.stop_now(k.trip, k.date, k.from as usize, lw.live);
        let alight = |k: &Known| self.stop_now(k.trip, k.date, k.to as usize, lw.live);
        let (first, last, n) = (rides.first()?, rides.last()?, rides.len());
        let seated = |gap: usize| gap > 0 && gap < n && self.goes_on(&rides[gap - 1], &rides[gap]);

        // Before which ride (`n`: after the last) one stays at each via: where one gets off or on there, or else where the walk to it and on is shortest.
        let (mut stays, mut places) = (vec![0 as Secs; n + 1], vec![None; n + 1]);
        // (the first gap still to come, and the ride one may still be on)
        let (mut gap, mut on_ride) = (0, 0);
        for (j, via) in ends.vias.iter().enumerate() {
            let is_there = |s: StopIdx| via.station == Some(self.stop_station(s));
            let at_stop = (gap..=n).find(|&g| {
                !seated(g) && (g > 0 && is_there(alight(&rides[g - 1])) || g < n && is_there(board(&rides[g])))
            });
            let passed = || {
                (via.stay == 0 && via.station.is_some()).then_some(())?;
                (on_ride..n).find(|&g| {
                    let k = &rides[g];
                    self.trip_stops(k.trip)[k.from as usize..=k.to as usize].iter().any(|&s| is_there(s))
                })
            };
            if let Some(g) = at_stop {
                stays[g] += via.stay as Secs;
                (gap, on_ride) = (g, g);
            } else if let Some(g) = passed() {
                (gap, on_ride) = (g + 1, g);
            } else {
                let p = ends.profile;
                // (`wide`: farther than whoever opens it would walk on a search of their own)
                let walks = |g: usize, wide: bool| {
                    let far = |a, b| self.walk_between(a, b, p, FARTHEST_REACH).filter(|_| wide);
                    let to = match g {
                        0 if j > 0 => None,
                        0 => ends.direct.0.or_else(|| far(ends.from.0, &via.to)),
                        _ if wide => {
                            self.walk_to_end(&ends.walks[j][0], (&via.to, None), alight(&rides[g - 1]), true, p)
                        }
                        _ => in_lists(&ends.walks[j][0], alight(&rides[g - 1])),
                    }?;
                    let on = match g {
                        g if g == n && j + 1 < ends.vias.len() => None,
                        g if g == n => ends.direct.1.or_else(|| far(&via.from, ends.to.0)),
                        _ if wide => self.walk_to_end(&ends.walks[j][1], (&via.from, None), board(&rides[g]), false, p),
                        _ => in_lists(&ends.walks[j][1], board(&rides[g])),
                    }?;
                    Some((to + on, g, to, on))
                };
                let nearest = |wide: bool| {
                    let free = (gap..=n).filter(|&g| !seated(g) && places[g].is_none());
                    free.filter_map(|g| walks(g, wide)).min()
                };
                let (_, g, to, on) = nearest(false).or_else(|| nearest(true))?;
                places[g] = Some((j, to, on, stays[g]));
                (gap, on_ride) = (g, g);
            }
        }

        let mut legs = Vec::with_capacity(2 * n + 3);
        let (to, on) = (board(first), dep(first));
        let start = if let Some((j, there, w, _)) = places[0] {
            let on = on - stays[0];
            let start = on - w - ends.vias[j].stay as Secs - there;
            legs.push(Leg::ToVia { via: j as u8, from: NONE, dep: start, arr: start + there });
            legs.push(Leg::FromVia { via: j as u8, to, dep: on - w, arr: on });
            start
        } else {
            let w = self.walk_to_end(&ends.access, ends.from, to, false, ends.profile)?;
            let start = on - w - stays[0];
            legs.push(Leg::Access { to, dep: start, arr: start + w });
            start
        };
        for (g, k) in rides.iter().enumerate() {
            if g > 0 && !seated(g) {
                let (a, b, off, on) = (alight(&rides[g - 1]), board(k), arr(&rides[g - 1]), dep(k));
                if let Some((j, there, w, first)) = places[g] {
                    // (what one stays at the stop where one gets off, and then at the one where one gets on)
                    let (off, on) = (off + first, on - lw.margin - (stays[g] - first));
                    legs.push(Leg::ToVia { via: j as u8, from: a, dep: off, arr: off + there });
                    legs.push(Leg::FromVia { via: j as u8, to: b, dep: on - w, arr: on });
                } else {
                    let (var_m, fix_s, walk) = self.change_of(lw, ends.profile, a, b)?;
                    legs.push(Leg::Transfer {
                        from: a,
                        to: b,
                        dep: off,
                        arr: off + walk,
                        var_m,
                        fix_s,
                        stay: stays[g],
                    });
                }
            }
            legs.push(Leg::Ride {
                trip: k.trip,
                date: k.date,
                from_pos: k.from,
                to_pos: k.to,
                dep: dep(k),
                arr: arr(k),
                stay_seated: seated(g),
                onboard: false,
            });
        }
        let (from, off) = (alight(last), arr(last) + stays[n]);
        let end = if let Some((j, there, w, _)) = places[n] {
            let on = off + there + ends.vias[j].stay as Secs;
            legs.push(Leg::ToVia { via: j as u8, from, dep: off, arr: off + there });
            legs.push(Leg::FromVia { via: j as u8, to: NONE, dep: on, arr: on + w });
            on + w
        } else {
            let w = self.walk_to_end(&ends.egress, ends.to, from, true, ends.profile)?;
            legs.push(Leg::Egress { from, dep: off, arr: off + w });
            off + w
        };
        let changes = (1..n).filter(|&g| !seated(g)).count();
        Some(Journey { dep: start, arr: end, transfers: changes as u8, legs })
    }

    /// Between a stop and where the journey begins (or ends, `on`).
    fn walk_to_end(
        &self,
        known: &[&[(StopIdx, Secs)]; 2],
        (end, station): (&WalkEnd, Option<StationIdx>),
        s: StopIdx,
        on: bool,
        profile: &WalkProfile,
    ) -> Option<Secs> {
        if let Some(w) = in_lists(known, s) {
            return Some(w);
        }
        if station == Some(self.stop_station(s)) {
            return Some(0);
        }
        let stop = self.stop_end(s);
        let (a, b) = if on { (&stop, end) } else { (end, &stop) };
        self.walk_between(a, b, profile, FARTHEST_REACH).map(|w| w + ACCESS_BUFFER_S)
    }
    fn change_of(&self, lw: &Leeway, profile: &WalkProfile, a: StopIdx, b: StopIdx) -> Option<(u16, u16, Secs)> {
        if a == b {
            return Some((0, 0, 0));
        }
        if let Some((var_m, fix_s)) = lw.footpaths.get(a, b) {
            return Some((var_m, fix_s, walk_secs(var_m.into(), fix_s.into(), lw.speed).ceil() as Secs));
        }
        let secs = self.walk_between(&self.stop_end(a), &self.stop_end(b), profile, FAR_CHANGE_S)?;
        Some(((secs as f32 * lw.speed) as u16, 0, secs))
    }
}

/// What a ride is called by: as the apps write it when they keep or send one.
pub fn line_of(l: &pb::Line) -> &str {
    if l.name.is_empty() {
        &l.category
    } else {
        &l.name
    }
}
