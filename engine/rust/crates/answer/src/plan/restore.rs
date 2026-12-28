//! A journey that somebody sent or kept, put together again from its rides: these trains and no others, whatever a search of today would find.
//! docs/shared-trips.md
use super::*;
use kante_core::{Mode, FLAG_NO_DROPOFF};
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
/// The rides asked for as this timetable has them.
#[derive(Clone, Debug, Default)]
pub struct Wanted {
    /// None: one of them runs no more.
    pub rides: Option<Vec<Known>>,
    /// The same as `choose::rides_of` writes them.
    pub all: Option<String>,
    /// Without the bus and the tram before and after the way there: enough to know a journey by when one of these is another.
    pub main: Option<String>,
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
    /// The ride of that name in this timetable, and when it leaves by it. `after`: not before that, where it is not the very minute.
    pub fn known_ride(&self, ride: &Named, after: i64) -> Option<(Known, i64)> {
        let station = |id: &str| self.station_by_id(id.strip_prefix("st:")?);
        let (from, to, asked) = (station(&ride.from)?, station(&ride.to)?, i64::from(ride.dep) / 60 * 60);
        let (date, secs) = time::from_unix(asked - MOVED_S);
        let gets_there = |trip: TripIdx, pos: u16| {
            let flags = self.tt.pattern_flags(self.tt.trips[trip as usize].pattern);
            let stops = self.trip_stops(trip);
            (pos as usize + 1..stops.len())
                .find(|&p| self.stop_station(stops[p]) == to && flags[p] & FLAG_NO_DROPOFF == 0)
                .map(|p| p as u16)
        };
        let near: Vec<(Known, i64, bool)> = self
            .router
            .departures(&self.tt.stations[from as usize].stops, date, secs, DEPARTURES, None)
            .into_iter()
            .map(|e| (time::to_unix(date, e.dep), e))
            .take_while(|(dep, _)| *dep < asked + MOVED_S + 60)
            .filter_map(|(dep, e)| {
                let line = self.line_badge(e.trip);
                let known = Known { trip: e.trip, date: e.date, from: e.pos, to: gets_there(e.trip, e.pos)? };
                Some((known, dep, same_line(line_of(&line), &ride.line)))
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
        of_minute(true).0.or_else(moved).or_else(alone).map(|&(known, dep, _)| (known, dep))
    }

    pub fn wanted(&self, rides: &[Named]) -> Wanted {
        let (mut known, mut changes, mut after) = (Vec::new(), Vec::new(), i64::MIN);
        for r in rides {
            let found = self.known_ride(r, after);
            if let Some((k, _)) = found {
                after = time::to_unix(k.date, self.tt.arr(k.trip, k.to as usize));
            }
            if found.is_none_or(|(_, dep)| dep / 60 != i64::from(r.dep) / 60) {
                let station = r.from.strip_prefix("st:").and_then(|id| self.station_by_id(id));
                changes.push(pb::WantedChange {
                    stop: station.map_or_else(String::new, |s| self.tt.stations[s as usize].name.clone()),
                    dep: r.dep,
                    dep_now: found.map(|(_, dep)| wire::ts(dep)),
                });
            }
            known.push(found.map(|(k, _)| k));
        }
        let is_main = |r: &Option<Known>| {
            let mode = |k: Known| self.tt.trip_line(k.trip).mode;
            r.is_none_or(|k| !matches!(mode(k), Mode::Bus | Mode::Tram | Mode::Metro | Mode::OnDemand))
        };
        let named = |rides: &[Option<Known>]| {
            let name =
                |k: &Known| format!("{}|{}|{}|{}", self.tt.trip_gtfs_id(k.trip), time::fmt_date(k.date), k.from, k.to);
            let names = rides.iter().map(|k| k.as_ref().map(name)).collect::<Option<Vec<_>>>()?;
            (!names.is_empty()).then(|| names.join(" "))
        };
        let main = match (known.iter().position(is_main), known.iter().rposition(is_main)) {
            (Some(first), Some(last)) => named(&known[first..=last]),
            _ => None,
        };
        Wanted { all: named(&known), main, rides: known.into_iter().collect(), changes }
    }

    /// One trip that goes on as another: one stays seated.
    fn goes_on(&self, a: &Known, b: &Known) -> bool {
        b.from == 0
            && a.to as usize + 1 == self.trip_stops(a.trip).len()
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
        let board = |k: &Known| self.trip_stops(k.trip)[k.from as usize];
        let alight = |k: &Known| self.trip_stops(k.trip)[k.to as usize];
        let (first, last, n) = (rides.first()?, rides.last()?, rides.len());
        let seated = |gap: usize| gap > 0 && gap < n && self.goes_on(&rides[gap - 1], &rides[gap]);

        // Before which ride (`n`: after the last) one stays at each via: where one gets off or on there, or else where the walk to it and on is shortest.
        let (mut stays, mut places) = (vec![0 as Secs; n + 1], vec![None; n + 1]);
        let mut gap = 0;
        for (j, via) in ends.vias.iter().enumerate() {
            let is_there = |s: StopIdx| via.station == Some(self.stop_station(s));
            let at_stop = (gap..=n).find(|&g| {
                !seated(g) && (g > 0 && is_there(alight(&rides[g - 1])) || g < n && is_there(board(&rides[g])))
            });
            let passed = || {
                (via.stay == 0 && via.station.is_some()).then_some(())?;
                (gap..n).find(|&g| {
                    let k = &rides[g];
                    self.trip_stops(k.trip)[k.from as usize..=k.to as usize].iter().any(|&s| is_there(s))
                })
            };
            if let Some(g) = at_stop {
                stays[g] += via.stay as Secs;
                gap = g;
            } else if let Some(g) = passed() {
                gap = g;
            } else {
                let walks = |g: usize| {
                    let to = match g {
                        0 => ends.direct.0.filter(|_| j == 0),
                        _ => in_lists(&ends.walks[j][0], alight(&rides[g - 1])),
                    }?;
                    let on = match g {
                        g if g == n => ends.direct.1.filter(|_| j + 1 == ends.vias.len()),
                        _ => in_lists(&ends.walks[j][1], board(&rides[g])),
                    }?;
                    Some((to + on, g, to, on))
                };
                let (_, g, to, on) =
                    (gap..=n).filter(|&g| !seated(g) && places[g].is_none()).filter_map(walks).min()?;
                places[g] = Some((j, to, on));
                gap = g;
            }
        }

        let mut legs = Vec::with_capacity(2 * n + 3);
        let (to, on) = (board(first), dep(first));
        let start = if let Some((j, there, w)) = places[0] {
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
                if let Some((j, there, w)) = places[g] {
                    let on = on - lw.margin;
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
        let (from, off) = (alight(last), arr(last));
        let end = if let Some((j, there, w)) = places[n] {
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
