//! What a journey says of itself, by the times known now: when to leave and arrive, what runs late or not at all, which stop
//! is left out, which platform is another one, and how tight each change is. Facts only: the words are the apps'.
//! The rules, and why they are so: docs/journeys.md, "What a journey says".

use crate::pb;
use pb::leg::Kind;

/// With less than this to spare a change is tight.
pub const TIGHT_S: i64 = 120;
/// A change that was planned so stands while it lacks less than this for the walk it was planned with: one can hurry.
const SHORT_OF_WALK_S: i64 = 60;
/// Late is worth a word in a list from so many minutes on; early always is.
const LATE_MIN: i32 = 2;

fn late_min(live: bool, at: Option<u32>, aimed: Option<u32>) -> Option<i32> {
    let (at, aimed) = at.zip(aimed).filter(|_| live)?;
    // The delay must add up to the two displayed clock times, even across a minute boundary.
    i32::try_from(i64::from(at / 60) - i64::from(aimed / 60)).ok()
}

fn moved_from(c: &pb::StopCall) -> Option<String> {
    let was = c.planned_label.as_ref().filter(|p| !p.is_empty())?;
    // as_known replays a previously reported move without a current quay.
    if let Some(q) = &c.quay {
        kante_ways::identity::platform_changed(was, &q.label).then(|| was.clone())
    } else {
        Some(was.clone())
    }
}

/// `known`: the ride runs. Of one that does not, a stop has nothing to say.
fn stop(c: Option<&pb::StopCall>, board: bool, known: bool) -> pb::SaidStop {
    let Some(c) = c.filter(|_| known) else { return pb::SaidStop::default() };
    let (at, aimed) = if board { (c.dep, c.aimed_dep) } else { (c.arr, c.aimed_arr) };
    pb::SaidStop { left_out: c.skipped, late_min: late_min(c.live && !c.skipped, at, aimed), moved_from: moved_from(c) }
}

struct Ride<'a> {
    first: usize,
    last: usize,
    legs: Vec<&'a pb::RideLeg>,
}

/// The rides one boards: what one stays on board for belongs to the ride before.
fn rides(legs: &[pb::Leg]) -> Vec<Ride<'_>> {
    let mut out: Vec<Ride> = Vec::new();
    for (i, l) in legs.iter().enumerate() {
        let Some(Kind::Ride(r)) = &l.kind else { continue };
        match out.last_mut().filter(|p| r.stay_on_board && p.last + 1 == i) {
            Some(p) => {
                p.last = i;
                p.legs.push(r);
            }
            None => out.push(Ride { first: i, last: i, legs: vec![r] }),
        }
    }
    out
}

/// A change at the same platform comes with a walk of nothing.
fn is_empty(w: &pb::Walk) -> bool {
    w.kind() == pb::WalkKind::Transfer && w.distance_m == 0 && w.duration_s <= 0 && w.steps.is_empty()
}

/// Is it said as a walk: a few steps along the platform are none.
fn counts(w: &pb::Walk) -> bool {
    w.duration_s >= 30 || w.distance_m >= 10
}

/// From where one is at `arr` (`off`: the stop a ride brought one to) to the ride that leaves at `on`. `stay_s`: how long one wants to be on the way.
fn at_change(
    arr: Option<u32>,
    off: Option<&pb::StopCall>,
    on: Option<&pb::StopCall>,
    walks: &[&pb::Walk],
    stay_s: i64,
) -> pb::SaidChange {
    let asked = u32::try_from(stay_s).unwrap_or(0);
    let Some((arr, dep)) = arr.zip(on.and_then(|c| c.dep)) else {
        return pb::SaidChange { stay_s: asked, ..Default::default() };
    };
    let room = i64::from(dep) - i64::from(arr) - stay_s;
    let walk: i64 = walks.iter().map(|w| i64::from(w.duration_s)).sum();
    // (by way of a place one stays at, and walks on from, too late for the ride is too late)
    let place = off.is_none() || walks.iter().any(|w| matches!(w.kind(), pb::WalkKind::ToVia | pb::WalkKind::FromVia));
    let moved = [off, on].into_iter().flatten().any(|c| moved_from(c).is_some());
    let stands = !place && walks.iter().any(|w| !is_empty(w)) && !moved && room > 0 && walk - room < SHORT_OF_WALK_S;
    let spare = room - walk;
    let level = match spare {
        s if s < 0 && !stands => pb::ChangeLevel::Missed,
        s if s < TIGHT_S && !place => pb::ChangeLevel::Tight,
        _ => pb::ChangeLevel::Ok,
    };
    let secs = |s: i64| s.clamp(i32::MIN.into(), i32::MAX.into()) as i32;
    pb::SaidChange {
        level: level as i32,
        spare_s: Some(secs(spare)),
        tight_over_s: Some(secs(if place { room } else { room - TIGHT_S })),
        missed_over_s: (!stands).then(|| secs(room)),
        stay_s: asked,
        station_walk: None,
    }
}

/// One of its rides cannot be reached.
pub fn missed(j: &pb::Journey) -> bool {
    j.said.iter().flat_map(|s| s.first.iter().chain(&s.changes)).any(|c| c.level() == pb::ChangeLevel::Missed)
}

/// `dep`, `arr`: when the journey begins and ends. `stays`: the seconds one wants to stay on the way, each with the leg it is before or in.
pub fn say(legs: &[pb::Leg], dep: u32, arr: u32, stays: &[(usize, i64)]) -> pb::JourneySaid {
    let rides = rides(legs);
    let walk = |i: usize| match legs.get(i).map(|l| &l.kind) {
        Some(Some(Kind::Walk(w))) => Some(w),
        _ => None,
    };
    let said: Vec<pb::SaidRide> = rides
        .iter()
        .map(|r| {
            let cancelled = r.legs.iter().any(|l| l.cancelled);
            let mut board = stop(r.legs[0].from.as_ref(), true, !cancelled);
            board.left_out &= !r.legs[0].onboard;
            pb::SaidRide {
                first_leg: r.first as u32,
                last_leg: r.last as u32,
                cancelled,
                board: Some(board),
                alight: Some(stop(r.legs[r.legs.len() - 1].to.as_ref(), false, !cancelled)),
            }
        })
        .collect();
    let staying = |from: usize, to: usize| stays.iter().filter(|s| s.0 >= from && s.0 <= to).map(|s| s.1).sum::<i64>();
    let between = |from: usize, to: usize| (from..to).filter_map(walk).collect::<Vec<_>>();
    let changes = rides
        .windows(2)
        .map(|two| {
            let (from, to) = (two[0].last + 1, two[1].first);
            let off = two[0].legs[two[0].legs.len() - 1].to.as_ref();
            // (without the stop nothing is known, and the time is missing too)
            at_change(off.and_then(|c| c.arr), off, two[1].legs[0].from.as_ref(), &between(from, to), staying(from, to))
        })
        .collect();
    let first = walk(0).filter(|w| !rides.is_empty() && w.kind() == pb::WalkKind::ToVia);
    let set_out = walk(0).filter(|w| !rides.is_empty() && (counts(w) || first.is_some()));
    let end = rides.last().and_then(|r| r.legs[r.legs.len() - 1].to.as_ref()?.arr);
    let from_place = legs.len() > 1 && walk(legs.len() - 1).is_some_and(|w| w.kind() == pb::WalkKind::FromVia);
    let last_stay = if from_place { u32::try_from(staying(legs.len() - 1, legs.len())).unwrap_or(0) } else { 0 };
    // The walk at the end, and when it begins.
    let last = end.zip(legs.len().checked_sub(1).and_then(walk)).and_then(|(end, w)| {
        if w.kind() != pb::WalkKind::FromVia {
            return (counts(w) || w.door.is_some() || w.dep > end).then_some((w, w.dep));
        }
        // (from a place: after the stay there, not after the planner's own reserve too)
        let there = legs.len().checked_sub(2).and_then(walk).map_or(end, |to| to.arr);
        Some((w, there.saturating_add(last_stay)))
    });
    let runs = !said.iter().any(|r| r.cancelled) && rides.first().is_some_and(|r| !r.legs[0].onboard);
    let late = said.first().filter(|_| runs).and_then(|r| r.board.as_ref()?.late_min);
    pb::JourneySaid {
        leave: dep,
        be_there: set_out.map(|w| w.arr),
        arrive: match (last, end) {
            // (ride and walk then add up as one reads them: 11:32 and 3 min is 11:35)
            (Some((w, free)), _) => free.saturating_add(w.duration_s.max(0) as u32).saturating_add(30) / 60 * 60,
            (None, Some(end)) => end,
            _ => arr,
        },
        free_at: last.map(|l| l.1),
        late_min: late.filter(|m| !(0..LATE_MIN).contains(m)),
        first: first.map(|w| {
            at_change(
                Some(w.arr),
                None,
                rides[0].legs[0].from.as_ref(),
                &between(1, rides[0].first),
                staying(1, rides[0].first),
            )
        }),
        rides: said,
        changes,
        stay_s: last_stay,
    }
}

/// What an app keeps of a journey, and asks with while it is open (`Refresh`). The apps do the same; here it is for the tests.
pub fn hold(j: &pb::Journey) -> pb::HeldJourney {
    use pb::held_leg::Kind as Held;
    let leg = |k: &Kind| match k {
        Kind::Ride(r) => {
            let (from, to) = (r.from.clone().unwrap_or_default(), r.to.clone().unwrap_or_default());
            Held::Ride(pb::HeldRide {
                trip_id: r.trip_id.clone(),
                service_date: r.service_date.clone(),
                from_seq: from.seq,
                to_seq: to.seq,
                dep: from.dep,
                arr: to.arr,
                stay_on_board: r.stay_on_board,
                onboard: r.onboard,
                cancelled: r.cancelled,
                ..Default::default()
            })
        }
        Kind::Walk(w) => Held::Walk(pb::HeldWalk {
            kind: w.kind,
            dep: w.dep,
            duration_s: w.duration_s,
            distance_m: w.distance_m,
            door: w.door.is_some(),
        }),
    };
    pb::HeldJourney {
        legs: j.legs.iter().map(|l| pb::HeldLeg { kind: l.kind.as_ref().map(leg) }).collect(),
        said: j.said.clone(),
    }
}

/// So long after its arrival nothing new is expected of a ride.
const OVER_S: u32 = 120;
/// No stay is longer (a request can say anything).
const LONGEST_STAY_S: u32 = 2 * 86_400;

/// A ride that was over when the app last asked for it: it need not be asked for again.
pub fn is_over(h: &pb::HeldRide) -> bool {
    h.last_arr.zip(h.last_at).is_some_and(|(arr, at)| arr.saturating_add(OVER_S) <= at)
}

/// What is known from before of the stops where one gets on and off the ride at leg `i` (one stays on board from leg to leg of a ride).
fn known(j: &pb::HeldJourney, i: usize) -> [Option<&pb::SaidStop>; 2] {
    let rides = || j.said.iter().flat_map(|s| &s.rides);
    [
        rides().find(|r| r.first_leg as usize == i).and_then(|r| r.board.as_ref()),
        rides().find(|r| r.last_leg as usize == i).and_then(|r| r.alight.as_ref()),
    ]
}

/// The trip has the stops where one gets on and off.
pub fn fits(h: &pb::HeldRide, trip: &pb::Trip) -> bool {
    let has = |seq: u32| trip.calls.iter().any(|c| c.seq == seq);
    h.from_seq <= h.to_seq && has(h.from_seq) && has(h.to_seq)
}

/// The trip of the ride at leg `i`, when there is news in it: more than the timetable at these stops, where more was known.
pub fn news<'a>(j: &pb::HeldJourney, i: usize, h: &pb::HeldRide, trips: &'a [pb::Trip]) -> Option<&'a pb::Trip> {
    let trip = trips.iter().find(|t| t.trip_id == h.trip_id && t.service_date == h.service_date)?;
    if trip.live() == pb::LiveState::Stale {
        return None;
    }
    let live = |s: &pb::SaidStop| s.left_out || s.late_min.is_some() || s.moved_from.is_some();
    let was_live = h.cancelled || known(j, i).into_iter().flatten().any(live);
    // (a train under way can have live times only from its next stop on)
    let is_live = trip.live() != pb::LiveState::Timetable
        && (trip.cancelled
            || trip.calls.iter().any(|c| (c.seq == h.from_seq || c.seq == h.to_seq) && (c.live || c.skipped)));
    (!is_over(h) && (is_live || !was_live) && fits(h, trip)).then_some(trip)
}

/// The ride at leg `i` as known last. `before`: as in `as_run`.
fn as_known(j: &pb::HeldJourney, i: usize, h: &pb::HeldRide, before: &mut u32) -> pb::RideLeg {
    let [board, alight] = known(j, i);
    let mut call = |seq: u32, at: Option<u32>, said: Option<&pb::SaidStop>| {
        let said = said.cloned().unwrap_or_default();
        let at = at.map(|t| (*before).max(t));
        *before = at.unwrap_or(*before);
        let aimed = at.zip(said.late_min).and_then(|(t, m)| u32::try_from(i64::from(t) - i64::from(m) * 60).ok());
        pb::StopCall {
            seq,
            arr: at,
            dep: at,
            aimed_arr: aimed,
            aimed_dep: aimed,
            live: said.late_min.is_some(),
            skipped: said.left_out,
            planned_label: said.moved_from,
            ..Default::default()
        }
    };
    pb::RideLeg {
        from: Some(call(h.from_seq, h.last_dep.or(h.dep), board)),
        to: Some(call(h.to_seq, h.last_arr.or(h.arr), alight)),
        cancelled: h.cancelled,
        ..Default::default()
    }
}

/// The ride as `trip` runs. No stop is reached before the one `before` it: forecasts of two stops can cross.
fn as_run(h: &pb::HeldRide, trip: &pb::Trip, before: &mut u32) -> pb::RideLeg {
    let mut ride = pb::RideLeg { cancelled: trip.cancelled, ..Default::default() };
    for c in trip.calls.iter().filter(|c| (h.from_seq..=h.to_seq).contains(&c.seq)) {
        let (mut arr, mut dep) = (c.arr, c.dep);
        for t in [&mut arr, &mut dep].into_iter().flatten().filter(|_| !c.skipped) {
            *t = (*before).max(*t);
            *before = *t;
        }
        // (on board already, one can get off at the very stop it is planned from)
        for (seq, end) in [(h.from_seq, &mut ride.from), (h.to_seq, &mut ride.to)] {
            if c.seq == seq {
                *end = Some(pb::StopCall { arr, dep, ..c.clone() });
            }
        }
    }
    ride
}

/// `j` with something said of each of its rides. Of one an app has put in itself, in the whole journey or as another vehicle than planned, nothing was said yet:
/// a delay is in the times it holds already. No stay is known where nothing was said at all.
pub fn fill(j: &mut pb::HeldJourney, trips: &[pb::Trip]) {
    use pb::held_leg::Kind as Held;
    let stop = |h: &pb::HeldRide, on: bool| {
        let (seq, at) = if on { (h.from_seq, h.last_dep.or(h.dep)) } else { (h.to_seq, h.last_arr.or(h.arr)) };
        let trip = trips.iter().find(|t| t.trip_id == h.trip_id && t.service_date == h.service_date);
        let call = trip.and_then(|t| t.calls.iter().find(|c| c.seq == seq));
        let aimed = call.and_then(|c| if on { c.aimed_dep.or(c.dep) } else { c.aimed_arr.or(c.arr) });
        Some(pb::SaidStop { late_min: late_min(at != aimed, at, aimed), ..Default::default() })
    };
    let leave = match j.legs.first().and_then(|l| l.kind.as_ref()) {
        Some(Held::Walk(w)) => w.dep,
        Some(Held::Ride(h)) => h.dep.or(h.arr).unwrap_or(0),
        None => 0,
    };
    let said = j.said.get_or_insert_with(|| pb::JourneySaid { leave, ..Default::default() });
    for (i, l) in (0..).zip(&j.legs) {
        let Some(Held::Ride(h)) = &l.kind else { continue };
        if !said.rides.iter().any(|r| (r.first_leg..=r.last_leg).contains(&i)) {
            let (board, alight) = (stop(h, true), stop(h, false));
            said.rides.push(pb::SaidRide { first_leg: i, last_leg: i, cancelled: h.cancelled, board, alight });
        }
    }
}

/// What it says with the times a device knows better itself, for one: it is on that train. Such a trip counts whatever was known of it, also where it should be
/// over by that. The apps ask this of their own library: nothing of it goes to the server.
pub fn by_own(mut j: pb::HeldJourney, mut trips: Vec<pb::Trip>) -> Option<pb::JourneySaid> {
    for t in &mut trips {
        t.set_live(pb::LiveState::Observed);
    }
    for l in &mut j.legs {
        let Some(pb::held_leg::Kind::Ride(h)) = &mut l.kind else { continue };
        if trips.iter().any(|t| t.trip_id == h.trip_id && t.service_date == h.service_date) {
            h.last_at = None;
        }
    }
    fill(&mut j, &trips);
    held(&j, &trips)
}

/// What a journey one holds says now that its trips run as in `trips`. None: it is no journey, or not known what it said (`fill`).
pub fn held(j: &pb::HeldJourney, trips: &[pb::Trip]) -> Option<pb::JourneySaid> {
    use pb::held_leg::Kind as Held;
    let was = j.said.as_ref()?;
    let mut rides: Vec<Option<(pb::RideLeg, &pb::HeldRide, bool)>> = Vec::with_capacity(j.legs.len());
    let mut before = 0;
    for (i, l) in j.legs.iter().enumerate() {
        rides.push(match l.kind.as_ref()? {
            Held::Walk(_) => None,
            Held::Ride(h) => {
                if !h.stay_on_board {
                    before = 0;
                }
                let fresh = news(j, i, h, trips);
                let ride = match fresh {
                    Some(trip) => as_run(h, trip, &mut before),
                    None => as_known(j, i, h, &mut before),
                };
                Some((pb::RideLeg { stay_on_board: h.stay_on_board, onboard: h.onboard, ..ride }, h, fresh.is_some()))
            }
        });
    }
    let on = |i: usize| rides.get(i)?.as_ref();
    let moved = |now: Option<u32>, was: Option<u32>| now.zip(was).map_or(0, |(n, w)| i64::from(n) - i64::from(w));
    let mut legs: Vec<pb::Leg> = Vec::with_capacity(j.legs.len());
    for (i, l) in j.legs.iter().enumerate() {
        let kind = match l.kind.as_ref()? {
            Held::Ride(_) => Kind::Ride(on(i)?.0.clone()),
            Held::Walk(h) => {
                let by = match (i.checked_sub(1).and_then(on), on(i + 1)) {
                    // (after a ride, it begins so much after that gets there)
                    (Some((r, h, _)), _) => moved(r.to.as_ref()?.arr, h.arr),
                    // The first moves with its ride since the journey was planned (a delay known then is in it): never later for one that does not come.
                    // One to a place on the way does not: one wants to stay there.
                    (None, Some((r, ride, _))) if i == 0 && h.kind() == pb::WalkKind::Access => {
                        let by = moved(r.from.as_ref()?.dep, ride.dep);
                        if r.cancelled {
                            by.min(0)
                        } else {
                            by
                        }
                    }
                    _ => 0,
                };
                let dep = u32::try_from(i64::from(h.dep) + by).ok()?;
                Kind::Walk(pb::Walk {
                    kind: h.kind,
                    dep,
                    arr: dep.checked_add_signed(h.duration_s.max(0))?,
                    duration_s: h.duration_s,
                    distance_m: h.distance_m,
                    door: h.door.then(Default::default),
                    ..Default::default()
                })
            }
        };
        legs.push(pb::Leg { kind: Some(kind) });
    }
    let dep = match legs.first()?.kind.as_ref()? {
        Kind::Walk(w) => w.dep,
        Kind::Ride(r) if r.onboard => was.leave,
        Kind::Ride(r) => r.from.as_ref()?.dep?,
    };
    let arr = match legs.last()?.kind.as_ref()? {
        Kind::Walk(w) => w.arr,
        Kind::Ride(r) => r.to.as_ref()?.arr?,
    };
    // The stays: before each ride boarded, and before a walk from a place at the end.
    let boarded: Vec<usize> = (0..legs.len()).filter(|&i| on(i).is_some_and(|r| !r.0.stay_on_board)).collect();
    let stay = |s: u32| i64::from(s.min(LONGEST_STAY_S));
    let mut stays = vec![(legs.len() - 1, stay(was.stay_s))];
    stays.extend(boarded.first().copied().zip(was.first.as_ref().map(|c| stay(c.stay_s))));
    stays.extend(boarded.iter().skip(1).copied().zip(was.changes.iter().map(|c| stay(c.stay_s))));
    let mut now = say(&legs, dep, arr, &stays);
    for ((pair, c), previous) in now.rides.windows(2).zip(&mut now.changes).zip(&was.changes) {
        let (i, j) = (pair[0].last_leg as usize, pair[1].first_leg as usize);
        let Some(Kind::Walk(w)) = &legs[i + 1].kind else { continue };
        if j == i + 2 && w.kind() == pb::WalkKind::Transfer {
            pb::StationWalk::refresh(previous, on(i)?, on(j)?, w.duration_s, c);
        }
    }
    Some(now)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn call(arr: Option<u32>, dep: Option<u32>) -> pb::StopCall {
        let quay = Some(pb::Quay { label: "4".into(), ..Default::default() });
        pb::StopCall { quay, arr, dep, aimed_arr: arr, aimed_dep: dep, live: true, ..Default::default() }
    }
    fn ride(dep: u32, arr: u32) -> pb::RideLeg {
        pb::RideLeg { from: Some(call(None, Some(dep))), to: Some(call(Some(arr), None)), ..Default::default() }
    }
    fn on(r: pb::RideLeg) -> pb::Leg {
        pb::Leg { kind: Some(Kind::Ride(r)) }
    }
    fn foot(kind: pb::WalkKind, dep: u32, secs: u32) -> pb::Leg {
        let w = pb::Walk { dep, arr: dep + secs, duration_s: secs as i32, ..Default::default() };
        pb::Leg { kind: Some(Kind::Walk(pb::Walk { kind: kind as i32, ..w })) }
    }
    const T: u32 = 1_800_000_000;
    /// A ride, a walk of `walk` seconds and a ride that leaves `room` seconds after the first gets there.
    fn change_of(walk: u32, room: i64, edit: impl Fn(&mut pb::RideLeg, &mut pb::RideLeg)) -> pb::SaidChange {
        let (mut a, mut b) = (ride(T, T + 600), ride((i64::from(T) + 600 + room) as u32, T + 9000));
        edit(&mut a, &mut b);
        let legs = [on(a), foot(pb::WalkKind::Transfer, T + 600, walk), on(b)];
        say(&legs, T, T + 9000, &[]).changes.remove(0)
    }
    fn level(c: &pb::SaidChange) -> pb::ChangeLevel {
        pb::ChangeLevel::try_from(c.level).unwrap()
    }

    #[test]
    fn a_change_is_missed_only_when_nobody_can_make_it() {
        use pb::ChangeLevel::{Missed, Ok, Tight};
        let plain = |walk, room| change_of(walk, room, |_, _| {});
        for (walk, room, want) in [
            (180, 300, Ok),
            (180, 299, Tight),
            (180, 180, Tight),
            (180, 121, Tight),  // 59 s short
            (180, 120, Missed), // 60 s short
            (30, 0, Missed),    // no time at all
            (0, 10, Tight),
            (0, 0, Tight),
        ] {
            assert_eq!(level(&plain(walk, room)), want, "a walk of {walk} s in {room} s");
        }
        let c = plain(180, 150);
        assert_eq!((c.spare_s, c.tight_over_s, c.missed_over_s), (Some(-30), Some(30), None));
        assert_eq!(plain(0, 60).missed_over_s, Some(60), "at the same platform no walk was planned that could stand");
        assert_eq!(plain(180, 100).missed_over_s, Some(100));
    }

    #[test]
    fn another_platform_is_another_walk() {
        use pb::ChangeLevel::{Missed, Tight};
        let from = |was: &str, now: &str| {
            change_of(180, 150, |_, b| {
                let c = b.from.as_mut().unwrap();
                c.planned_label = Some(was.into());
                c.quay.as_mut().unwrap().label = now.into();
            })
        };
        assert_eq!(level(&from("4", "7")), Missed);
        assert_eq!(level(&from("4AB", "4CD")), Tight);
        assert_eq!(level(&from("Platform 7", "Track 7")), Tight);
        assert_eq!(level(&from("41/42", "41")), Missed);
        assert_eq!(level(&from("", "7")), Tight, "none was planned");
        assert_eq!(kante_ways::platform_key("Gleis 7 AB"), "7");
        assert_eq!(kante_ways::platform_key("Kante b"), "B");
    }

    #[test]
    fn a_stay_is_not_time_for_the_change() {
        let legs = [
            on(ride(T, T + 600)),
            foot(pb::WalkKind::ToVia, T + 600, 300),
            foot(pb::WalkKind::FromVia, T + 2700, 300),
            on(ride(T + 3000, T + 9000)),
        ];
        let said = |stay| say(&legs, T, T + 9000, &[(2, stay)]).changes.remove(0);
        assert_eq!((level(&said(1800)), said(1800).spare_s), (pb::ChangeLevel::Ok, Some(0)));
        assert_eq!(level(&said(1801)), pb::ChangeLevel::Missed, "from a place there is no planned change to stand");
        assert_eq!(said(1800).stay_s, 1800);
        // the same place before the first ride
        let early = say(&legs[1..], T + 600, T + 9000, &[(1, 1900)]);
        assert_eq!((early.changes.len(), early.first.unwrap().spare_s), (0, Some(-100)));
        // ... and after the last: the planner's own reserve is not waited for
        let mut end = legs[..3].to_vec();
        end[2] = foot(pb::WalkKind::FromVia, T + 1530, 300);
        let s = say(&end, T, T + 1830, &[(2, 600)]);
        assert_eq!((s.free_at, s.arrive), (Some(T + 1500), T + 1800));
    }

    #[test]
    fn some_steps_along_the_platform_are_no_walk() {
        let mut few = foot(pb::WalkKind::Egress, T + 640, 8);
        let legs = |w: pb::Leg| [on(ride(T, T + 640)), w];
        let s = say(&legs(few.clone()), T, T + 648, &[]);
        assert_eq!((s.free_at, s.arrive), (None, T + 640));
        if let Some(Kind::Walk(w)) = &mut few.kind {
            w.door = Some(Default::default());
        }
        assert_eq!(say(&legs(few), T, T + 648, &[]).arrive, T + 660, "but to a door it is one");
    }

    #[test]
    fn an_open_journey_moves_with_its_trips() {
        // A walk, a ride of 1000 s, a walk to a place 100 s after it, a stay of 600 s, a walk on.
        let calls = |dep: u32, arr: u32| {
            let at = |seq, c| pb::StopCall { seq, ..c };
            vec![at(0, call(None, Some(dep))), at(1, call(Some(arr), None))]
        };
        let planned = pb::RideLeg {
            trip_id: "a".into(),
            from: calls(T + 200, 0).first().cloned(),
            to: calls(0, T + 1200).last().cloned(),
            ..Default::default()
        };
        let mut legs = vec![
            foot(pb::WalkKind::Access, T, 170),
            on(planned),
            foot(pb::WalkKind::ToVia, T + 1300, 300),
            foot(pb::WalkKind::FromVia, T + 2230, 240),
        ];
        let now = |legs: &[pb::Leg], stays: &[(usize, i64)], dep: u32, arr: u32, cancelled: bool| {
            let said = Some(say(legs, T, T + 9000, stays));
            let j = pb::Journey { legs: legs.to_vec(), said: said.clone(), ..Default::default() };
            let trip = |dep, arr, cancelled| {
                [pb::Trip { trip_id: "a".into(), calls: calls(dep, arr), cancelled, ..Default::default() }]
            };
            assert_eq!(held(&hold(&j), &trip(T + 200, T + 1200, false)), said, "nothing new");
            held(&hold(&j), &trip(dep, arr, cancelled)).unwrap()
        };
        let s = now(&legs, &[(3, 600)], T + 260, T + 1500, false);
        assert_eq!((s.leave, s.be_there, s.free_at), (T + 60, Some(T + 230), Some(T + 2500)));
        assert_eq!(s.arrive, T + 2760);
        assert_eq!(now(&legs, &[(3, 600)], T + 260, T + 1500, true).leave, T, "never later for one that does not come");
        assert_eq!(now(&legs, &[(3, 600)], T + 140, T + 1200, true).leave, T - 60);
        // A walk at the end keeps what it waits after the ride; forecasts that cross are put in order.
        legs.truncate(2);
        legs.push(foot(pb::WalkKind::Egress, T + 1260, 180));
        let s = now(&legs, &[], T + 1700, T + 1650, false);
        assert_eq!((s.free_at, s.arrive), (Some(T + 1760), T + 1920));
        assert_eq!(held(&pb::HeldJourney::default(), &[]), None);
    }

    /// The trip `id` from stop 0 at `dep` to stop 1 at `arr`, planned for `aimed`.
    fn trip(id: &str, aimed: (u32, u32), late: Option<u32>) -> pb::Trip {
        let by = late.unwrap_or(0);
        let mut calls = [call(None, Some(aimed.0 + by)), call(Some(aimed.1 + by), None)];
        for (seq, c) in calls.iter_mut().enumerate() {
            (c.seq, c.live) = (seq as u32, late.is_some());
            (c.aimed_dep, c.aimed_arr) = (c.dep.map(|d| d - by), c.arr.map(|a| a - by));
        }
        let live = if late.is_some() { pb::LiveState::Predicted } else { pb::LiveState::Timetable };
        pb::Trip { trip_id: id.into(), calls: calls.to_vec(), live: live as i32, ..Default::default() }
    }
    fn ride_of(t: &pb::Trip) -> pb::Leg {
        let (from, to) = (t.calls.first().cloned(), t.calls.last().cloned());
        on(pb::RideLeg { trip_id: t.trip_id.clone(), from, to, ..Default::default() })
    }
    fn holding(legs: &[pb::Leg], stays: &[(usize, i64)]) -> pb::HeldJourney {
        let time = |l: &pb::Leg, first: bool| match l.kind.as_ref().unwrap() {
            Kind::Walk(w) => Some(if first { w.dep } else { w.arr }),
            Kind::Ride(r) if first => r.from.as_ref()?.dep,
            Kind::Ride(r) => r.to.as_ref()?.arr,
        };
        let (dep, arr) = (time(&legs[0], true).unwrap(), time(legs.last().unwrap(), false).unwrap());
        hold(&pb::Journey { legs: legs.to_vec(), said: Some(say(legs, dep, arr, stays)), ..Default::default() })
    }
    fn held_ride(j: &mut pb::HeldJourney, i: usize) -> &mut pb::HeldRide {
        match j.legs[i].kind.as_mut() {
            Some(pb::held_leg::Kind::Ride(h)) => h,
            _ => panic!("leg {i} is no ride"),
        }
    }

    #[test]
    fn a_saved_through_ride_uses_the_last_legs_stop() {
        let a = trip("a", (T, T + 300), None);
        let mut b = trip("b", (T + 360, T + 900), Some(0));
        let mut next = ride_of(&b);
        let Some(Kind::Ride(r)) = &mut next.kind else { unreachable!() };
        r.stay_on_board = true;
        let saved = holding(&[ride_of(&a), next], &[]);
        b.calls[1].skipped = true;
        let now = held(&saved, &[a, b]).unwrap();
        assert!(now.changes.is_empty());
        let [ride] = now.rides.as_slice() else { panic!("expected one through ride") };
        assert_eq!((ride.first_leg, ride.last_leg), (0, 1));
        assert!(ride.alight.as_ref().unwrap().left_out);
    }

    #[test]
    fn what_was_known_of_a_ride_stands_when_there_is_no_news_of_it() {
        let (a, b) = ((T, T + 600), (T + 1200, T + 1800));
        let legs =
            [ride_of(&trip("a", a, None)), foot(pb::WalkKind::Transfer, T + 600, 120), ride_of(&trip("b", b, None))];
        let mut j = holding(&legs, &[]);
        // The first runs 5 min late, and the app writes it down.
        let s = held(&j, &[trip("a", a, Some(300)), trip("b", b, None)]).unwrap();
        assert_eq!((s.leave, s.late_min, s.changes[0].spare_s), (T + 300, Some(5), Some(180)));
        let h = held_ride(&mut j, 0);
        (h.last_dep, h.last_arr, h.last_at) = (Some(T + 300), Some(T + 900), Some(T + 60));
        j.said = Some(s.clone());
        // Then nobody knows it any more, or only the timetable: the second is brought up to date all the same.
        for gone in [vec![], vec![trip("a", a, None)]] {
            let now = held(&j, &[gone, vec![trip("b", b, Some(120))]].concat()).unwrap();
            assert_eq!((now.leave, now.rides[0].clone()), (s.leave, s.rides[0].clone()));
            assert_eq!((now.changes[0].spare_s, now.arrive), (Some(300), T + 1920));
        }
        // Over when it was asked for last: news of it is none.
        held_ride(&mut j, 0).last_at = Some(T + 1020);
        assert!(is_over(held_ride(&mut j, 0)));
        assert_eq!(held(&j, &[trip("a", a, Some(0)), trip("b", b, None)]).unwrap().changes[0].spare_s, Some(180));
        // Cancelled, left out or at another platform stays so as well.
        held_ride(&mut j, 0).last_at = None;
        let mut off = trip("b", b, Some(0));
        off.cancelled = true;
        j.said = held(&j, &[trip("a", a, Some(0)), off]);
        assert!(j.said.as_ref().unwrap().rides[1].cancelled);
        held_ride(&mut j, 2).cancelled = true; // (the app writes it down)
        assert!(held(&j, &[]).unwrap().rides[1].cancelled);
        assert!(held(&j, &[trip("b", b, None)]).unwrap().rides[1].cancelled);
        assert!(!held(&j, &[trip("b", b, Some(0))]).unwrap().rides[1].cancelled);
        held_ride(&mut j, 2).cancelled = false;
        let mut skips = trip("b", b, Some(0));
        (skips.calls[1].skipped, skips.calls[0].planned_label) = (true, Some("9".into()));
        let s = held(&j, &[skips]).unwrap();
        let (board, alight) = (s.rides[1].board.clone().unwrap(), s.rides[1].alight.clone().unwrap());
        assert!(!s.rides[1].cancelled && alight.left_out && board.moved_from.as_deref() == Some("9"));
        j.said = Some(s.clone());
        assert_eq!(held(&j, &[]).unwrap().rides[1], s.rides[1]);
        // Without what it said nothing can be said: the stays are not known.
        j.said = None;
        assert_eq!(held(&j, &[]), None);
    }

    #[test]
    fn who_is_on_the_train_knows_better_when_it_is_there() {
        let (a, b) = ((T, T + 600), (T + 1200, T + 1800));
        let walk = foot(pb::WalkKind::Transfer, T + 600, 120);
        let mut j = holding(&[ride_of(&trip("a", a, Some(0))), walk, ride_of(&trip("b", b, Some(0)))], &[]);
        let own = |late| {
            let mut t = trip("a", a, Some(late));
            t.live = pb::LiveState::Timetable as i32;
            vec![t]
        };
        let s = by_own(j.clone(), own(300)).unwrap();
        assert_eq!((s.changes[0].spare_s, s.rides[0].alight.as_ref().unwrap().late_min), (Some(180), Some(5)));
        assert_eq!(s.rides[1], j.said.as_ref().unwrap().rides[1], "of the other nothing is new");
        // By what the engine heard last it was there long ago.
        let h = held_ride(&mut j, 0);
        (h.last_arr, h.last_at) = (Some(a.1), Some(a.1 + 900));
        assert_eq!(held(&j, &own(1200)).unwrap().changes[0].spare_s, Some(480));
        let s = by_own(j.clone(), own(1200)).unwrap();
        assert_eq!((level(&s.changes[0]), s.changes[0].spare_s), (pb::ChangeLevel::Missed, Some(-720)));
        assert_eq!(by_own(pb::HeldJourney::default(), own(0)), None);
    }

    #[test]
    fn a_trip_an_app_has_put_together_says_the_same() {
        let (a, b) = ((T, T + 600), (T + 1200, T + 1800));
        let walk = || foot(pb::WalkKind::Transfer, T + 900, 120);
        let trips = |late| [trip("a", a, late), trip("b", b, None)];
        // The first was 5 min late as it was put together: it holds the times, and no word.
        let legs = [ride_of(&trip("a", a, Some(300))), walk(), ride_of(&trip("b", b, None))];
        let mut j = holding(&legs, &[]);
        let s = j.said.take().unwrap();
        let ask = |j: &mut pb::HeldJourney, now: &[pb::Trip]| {
            fill(j, now);
            held(j, now)
        };
        assert_eq!((s.late_min, s.changes[0].spare_s), (Some(5), Some(180)));
        assert_eq!(ask(&mut j.clone(), &trips(Some(300))).as_ref(), Some(&s), "still as late");
        // Only the timetable is left, now and when it is asked for again; then nobody knows the trip.
        j.said = ask(&mut j, &trips(None));
        assert_eq!((j.said.as_ref(), held(&j, &trips(None)).as_ref()), (Some(&s), Some(&s)));
        assert_eq!(held(&j, &[]).as_ref(), Some(&s));
        assert_eq!(held(&j, &trips(Some(0))).unwrap().late_min, None, "on time again");
        // On board, without a departure any more.
        j.said = None;
        let h = held_ride(&mut j, 0);
        (h.onboard, h.dep) = (true, None);
        assert_eq!(ask(&mut j, &trips(Some(300))).unwrap().leave, T + 900);
        assert_eq!(ask(&mut pb::HeldJourney::default(), &[]), None);

        // On another second train, known to be 5 min late: only the timetable is left of it. The first says what it said.
        let mut j = holding(&legs, &[]);
        j.said.as_mut().unwrap().rides.pop();
        let h = held_ride(&mut j, 2);
        (h.trip_id, h.last_dep, h.last_arr) = ("c".into(), Some(b.0 + 300), Some(b.1 + 300));
        let now = ask(&mut j, &[trip("a", a, None), trip("c", b, None)]).unwrap();
        let late = |r: &pb::SaidRide| r.board.as_ref().unwrap().late_min;
        assert_eq!((late(&now.rides[0]), late(&now.rides[1]), now.changes[0].spare_s), (Some(5), Some(5), Some(480)));

        // Half a minute early, in the previous clock minute.
        let known = |j: &pb::HeldJourney| {
            let mut j = j.clone();
            j.said = None;
            fill(&mut j, &trips(None));
            let r = j.said.unwrap().rides[0].clone();
            (r.board.unwrap().late_min, r.alight.unwrap().late_min)
        };
        let mut j = holding(&[ride_of(&trip("a", a, None))], &[]);
        assert_eq!(known(&j), (None, None));
        let h = held_ride(&mut j, 0);
        (h.dep, h.arr) = (Some(T - 30), Some(T + 600 + 300));
        assert_eq!(known(&j), (Some(-1), Some(5)));
        // On board at the last stop already, which has no departure: its arrival is late.
        let h = held_ride(&mut j, 0);
        (h.dep, h.from_seq) = (None, h.to_seq);
        assert_eq!(known(&j), (None, Some(5)));
    }

    #[test]
    fn what_was_known_stands_stop_by_stop_and_train_by_train() {
        // One stays on board from the first train to the second, and changes to a third.
        let (a, b, c) = ((T, T + 1800), (T + 1860, T + 3600), (T + 3780, T + 5000));
        let mut second = ride_of(&trip("b", b, None));
        if let Some(Kind::Ride(r)) = &mut second.kind {
            (r.stay_on_board, r.cancelled) = (true, true);
        }
        let walk = foot(pb::WalkKind::Transfer, T + 3600, 60);
        let mut j = holding(&[ride_of(&trip("a", a, None)), second, walk, ride_of(&trip("c", c, None))], &[]);
        assert!(j.said.as_ref().unwrap().rides[0].cancelled);
        // The second runs after all: it was not the first that was cancelled.
        let now = |j: &pb::HeldJourney, t: pb::Trip| held(j, &[t]).unwrap();
        assert!(!now(&j, trip("b", b, Some(0))).rides[0].cancelled);
        // The first gets there later than the second is expected to: neither does the second get there before.
        let h = held_ride(&mut j, 0);
        (h.last_dep, h.last_arr) = (Some(T + 2000), Some(T + 3700));
        assert_eq!(now(&j, trip("b", b, Some(0))).changes[0].spare_s, Some(20));

        // Live times only from a later stop on say nothing new of these two.
        let mut j = holding(&[ride_of(&trip("a", a, Some(300)))], &[]);
        let mut ahead = trip("a", a, None);
        ahead.live = pb::LiveState::Predicted as i32;
        assert_eq!(now(&j, ahead.clone()).late_min, Some(5));
        ahead.calls[1].live = true;
        assert_eq!(now(&j, ahead.clone()).late_min, None);
        j.said.as_mut().unwrap().rides.clear(); // (nothing was known: the timetable is as good as any)
        ahead.calls[1].live = false;
        assert!(news(&j, 0, held_ride(&mut j.clone(), 0), &[ahead]).is_some());
    }

    #[test]
    fn on_board_already_and_places_at_the_ends() {
        let a = (T + 600, T + 1200);
        let now = |j: &pb::HeldJourney, late: u32| held(j, &[trip("a", a, Some(late))]).unwrap();
        // One gets off at the very next stop: the ride is that one stop, and one has long set out.
        let stop = pb::StopCall { seq: 1, ..call(Some(T + 1200), Some(T + 1260)) };
        let on_board =
            pb::RideLeg { from: Some(stop.clone()), to: Some(stop.clone()), onboard: true, ..Default::default() };
        let mut j = holding(
            &[on(pb::RideLeg { trip_id: "a".into(), ..on_board }), foot(pb::WalkKind::Egress, T + 1200, 120)],
            &[],
        );
        j.said.as_mut().unwrap().leave = T + 900;
        let mut later = trip("a", a, Some(60));
        (later.calls[1].arr, later.calls[1].dep) = (Some(T + 1260), Some(T + 1320));
        let s = held(&j, &[later]).unwrap();
        assert_eq!((s.leave, s.arrive, s.late_min), (T + 900, T + 1380, None));
        // A stay where the last ride ends, and a walk on from there.
        let planned = ride_of(&trip("a", a, None));
        let j = holding(&[planned.clone(), foot(pb::WalkKind::FromVia, T + 3030, 300)], &[(1, 1800)]);
        assert_eq!((j.said.as_ref().unwrap().arrive, now(&j, 120).arrive), (T + 3300, T + 3420));
        // Walked to a place and stayed: a ride that leaves early is missed, one does not get there earlier.
        let j = holding(&[foot(pb::WalkKind::ToVia, T, 300), planned.clone()], &[(1, 300)]);
        assert_eq!(j.said.as_ref().unwrap().first.as_ref().unwrap().spare_s, Some(0));
        let mut early = trip("a", a, Some(0));
        early.calls[0].dep = Some(T + 480);
        let s = held(&j, &[early]).unwrap();
        assert_eq!((s.leave, s.first.unwrap().level()), (T, pb::ChangeLevel::Missed));
        // Another vehicle than planned: what follows still moves by how much later one gets there.
        let mut j = holding(&[planned, foot(pb::WalkKind::Egress, T + 1200, 120)], &[]);
        held_ride(&mut j, 0).trip_id = "b".into();
        assert_eq!(held(&j, &[trip("b", (T + 1500, T + 2100), Some(0))]).unwrap().arrive, T + 2220);
        // On foot only.
        let j = holding(&[foot(pb::WalkKind::Direct, T, 600)], &[]);
        assert_eq!(held(&j, &[]), j.said);
        // A request can say anything.
        let mut j =
            holding(&[foot(pb::WalkKind::ToVia, T, 300), foot(pb::WalkKind::FromVia, u32::MAX - 700, 600)], &[]);
        j.said.as_mut().unwrap().stay_s = u32::MAX;
        assert!(held(&j, &[]).is_some());
    }

    #[test]
    fn staying_on_board_is_one_ride() {
        let (mut second, mut third) = (ride(T + 660, T + 1200), ride(T + 1500, T + 2000));
        (second.stay_on_board, second.cancelled) = (true, true);
        third.from.as_mut().unwrap().skipped = true;
        let legs = [on(ride(T, T + 600)), on(second), on(third)];
        let s = say(&legs, T, T + 2000, &[]);
        assert_eq!(
            s.rides.iter().map(|r| (r.first_leg, r.last_leg, r.cancelled)).collect::<Vec<_>>(),
            [(0, 1, true), (2, 2, false)]
        );
        assert!(s.rides[1].board.as_ref().unwrap().left_out);
        assert_eq!(s.changes.len(), 1);
    }

    #[test]
    fn times_and_delay() {
        assert_eq!(late_min(true, Some(T + 30), Some(T + 60)), Some(-1));
        assert_eq!(late_min(true, Some(T), Some(T + 30)), Some(0));
        let mut r = ride(T + 200, T + 900);
        r.from.as_mut().unwrap().aimed_dep = Some(T + 120); // 03:20 instead of 02:00
        let legs = |r: &pb::RideLeg| {
            [foot(pb::WalkKind::Access, T, 150), on(r.clone()), foot(pb::WalkKind::Egress, T + 900, 100)]
        };
        let s = say(&legs(&r), T, T + 1000, &[]);
        assert_eq!((s.leave, s.be_there, s.free_at), (T, Some(T + 150), Some(T + 900)));
        assert_eq!(s.arrive, T + 1020, "to the full minute after a walk");
        assert_eq!((s.late_min, s.rides[0].board.as_ref().unwrap().late_min), (None, Some(1)));
        r.from.as_mut().unwrap().aimed_dep = Some(T + 119); // 03:20 instead of 01:59
        assert_eq!(say(&legs(&r), T, T + 1000, &[]).late_min, Some(2));
        let mut off = legs(&r).to_vec();
        off.push(on(pb::RideLeg { cancelled: true, ..ride(T + 2000, T + 3000) }));
        assert_eq!(say(&off, T, T + 3000, &[]).late_min, None, "it cannot be made anyway");
        r.onboard = true;
        assert_eq!(say(&legs(&r), T, T + 1000, &[]).late_min, None, "one is on it");
        r.onboard = false;
        r.from.as_mut().unwrap().aimed_dep = Some(T + 260);
        assert_eq!(say(&legs(&r), T, T + 1000, &[]).late_min, Some(-1));
        r.from.as_mut().unwrap().live = false;
        assert_eq!(say(&legs(&r), T, T + 1000, &[]).rides[0].board.as_ref().unwrap().late_min, None);
    }

    #[test]
    fn stale_trip_is_not_news_and_keeps_last_observation() {
        let mut r = ride(T + 180, T + 900);
        r.trip_id = "t1".into();
        r.service_date = "2026-06-01".into();
        r.from.as_mut().unwrap().seq = 0;
        r.from.as_mut().unwrap().aimed_dep = Some(T);
        r.to.as_mut().unwrap().seq = 1;
        let j = holding(&[on(r)], &[]);
        let stale = pb::Trip {
            trip_id: "t1".into(),
            service_date: "2026-06-01".into(),
            live: pb::LiveState::Stale as i32,
            calls: vec![
                pb::StopCall { seq: 0, aimed_dep: Some(T), ..call(None, Some(T + 60)) },
                pb::StopCall { seq: 1, aimed_arr: Some(T + 720), ..call(Some(T + 780), None) },
            ],
            ..Default::default()
        };
        let h = match j.legs[0].kind.as_ref().unwrap() {
            pb::held_leg::Kind::Ride(h) => h,
            _ => unreachable!(),
        };
        assert!(news(&j, 0, h, &[stale.clone()]).is_none());
        let after = held(&j, &[stale]).unwrap();
        assert_eq!(after.rides[0].board.as_ref().unwrap().late_min, Some(3));
    }
}
